// Mink Hot Reload startup hook.
//
// Wire protocol: newline-delimited JSON over a Unix domain socket.
//   Enabled only when MINK_HOT_RELOAD_SOCKET is non-empty; otherwise
//   Initialize() returns immediately without spawning a thread.
//   Every request is one UTF-8 JSON object terminated by '\n'; every response
//   is one UTF-8 JSON object terminated by '\n' (no nested newlines).
//
// Capabilities / ping:
//   Request:  { "id": <number|string>, "command": "ping" | "capabilities" }
//   Response: { "id": <echoed id>, "ok": true,
//               "is_supported": <bool>,
//               "assemblies": [ { "name": <string>,
//                                 "module_version_id": <uuid>,
//                                 "path": <string> } ] }
//
// Apply delta (command may be omitted; defaults to "apply"):
//   Request:  { "id": <number|string>, "command": "apply",
//               "module_id": <uuid string>,
//               "assembly_name": <string>,
//               "metadata_delta_b64": <base64>,
//               "il_delta_b64": <base64>,
//               "pdb_delta_b64": <base64, may be empty> }
//   Response: { "id": <echoed id>, "ok": true }
//          or { "id": <echoed id>, "ok": false, "error": <string> }
//
// The debug session listens on the socket before launching the target app.
// The hook connects once on a background thread, serves requests until the
// socket closes, then exits cleanly. No exception escapes into the host app.

using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Sockets;
using System.Reflection;
using System.Reflection.Metadata;
using System.Text;
using System.Text.Json;
using System.Threading;

internal class StartupHook
{
    private const int ConnectAttempts = 40;
    private const int ConnectRetryDelayMs = 50;

    public static void Initialize()
    {
        try
        {
            string? socketPath = Environment.GetEnvironmentVariable("MINK_HOT_RELOAD_SOCKET");
            if (string.IsNullOrEmpty(socketPath))
            {
                return;
            }
            var thread = new Thread(() => Run(socketPath!))
            {
                IsBackground = true,
                Name = "MinkHotReload",
            };
            thread.Start();
        }
        catch
        {
            // Startup hooks must never prevent the host application from running.
        }
    }

    private static void Run(string socketPath)
    {
        try
        {
            using Socket? socket = Connect(socketPath);
            if (socket is null)
            {
                return;
            }
            using var stream = new NetworkStream(socket, ownsSocket: true);
            using var reader = new StreamReader(stream, new UTF8Encoding(false), false, 8192, leaveOpen: true);
            using var writer = new StreamWriter(stream, new UTF8Encoding(false), 8192, leaveOpen: true)
            {
                AutoFlush = true,
                NewLine = "\n",
            };
            while (true)
            {
                string? line;
                try
                {
                    line = reader.ReadLine();
                }
                catch
                {
                    return;
                }
                if (line is null)
                {
                    return;
                }
                if (line.Length == 0)
                {
                    continue;
                }
                string response = Handle(line);
                try
                {
                    writer.WriteLine(response);
                }
                catch
                {
                    return;
                }
            }
        }
        catch
        {
            // Connection failures are silently ignored; the app keeps running.
        }
    }

    private static Socket? Connect(string socketPath)
    {
        for (int attempt = 0; attempt < ConnectAttempts; attempt++)
        {
            var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            try
            {
                socket.Connect(new UnixDomainSocketEndPoint(socketPath));
                return socket;
            }
            catch (SocketException) when (attempt + 1 < ConnectAttempts)
            {
                socket.Dispose();
                Thread.Sleep(ConnectRetryDelayMs);
            }
            catch
            {
                socket.Dispose();
                return null;
            }
        }
        return null;
    }

    private static string Handle(string line)
    {
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(line);
        }
        catch (Exception error)
        {
            return ErrorResponse(null, "Invalid JSON request: " + error.Message);
        }
        using (document)
        {
            try
            {
                JsonElement root = document.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    return ErrorResponse(null, "Request must be a JSON object.");
                }
                JsonElement? id = root.TryGetProperty("id", out JsonElement idElement)
                    ? idElement.Clone()
                    : null;
                string? command = root.TryGetProperty("command", out JsonElement commandElement)
                    && commandElement.ValueKind == JsonValueKind.String
                    ? commandElement.GetString()
                    : null;
                if (command is null || string.Equals(command, "apply", StringComparison.OrdinalIgnoreCase))
                {
                    return Apply(root, id);
                }
                if (string.Equals(command, "ping", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(command, "capabilities", StringComparison.OrdinalIgnoreCase))
                {
                    return Capabilities(id);
                }
                return ErrorResponse(id, "Unknown command '" + command + "'.");
            }
            catch (Exception error)
            {
                return ErrorResponse(null, "Failed to handle request: " + error.Message);
            }
        }
    }

    private static string Capabilities(JsonElement? id)
    {
        bool supported = IsSupported();
        var assemblies = new List<Dictionary<string, object?>>();
        foreach (Assembly assembly in AppDomain.CurrentDomain.GetAssemblies())
        {
            try
            {
                if (assembly.IsDynamic)
                {
                    continue;
                }
                string? location = assembly.Location;
                if (string.IsNullOrEmpty(location))
                {
                    continue;
                }
                string? name = assembly.GetName().Name;
                Module? module = assembly.ManifestModule;
                if (string.IsNullOrEmpty(name) || module is null)
                {
                    continue;
                }
                assemblies.Add(new Dictionary<string, object?>
                {
                    ["name"] = name,
                    ["module_version_id"] = module.ModuleVersionId.ToString("D"),
                    ["path"] = location,
                });
            }
            catch
            {
                // Skip assemblies that reject metadata inspection.
            }
        }
        assemblies.Sort((left, right) => string.CompareOrdinal(
            left["name"] as string,
            right["name"] as string));
        var response = new Dictionary<string, object?>
        {
            ["id"] = id,
            ["ok"] = true,
            ["is_supported"] = supported,
            ["assemblies"] = assemblies,
        };
        return JsonSerializer.Serialize(response);
    }

    private static string Apply(JsonElement root, JsonElement? id)
    {
        string? moduleIdText = OptionalString(root, "module_id");
        string? assemblyName = OptionalString(root, "assembly_name");
        string? metadataB64 = OptionalString(root, "metadata_delta_b64");
        string? ilB64 = OptionalString(root, "il_delta_b64");
        string? pdbB64 = OptionalString(root, "pdb_delta_b64");
        if (string.IsNullOrEmpty(metadataB64) && string.IsNullOrEmpty(ilB64))
        {
            return ErrorResponse(id, "Missing metadata_delta_b64 and il_delta_b64.");
        }
        byte[] metadata;
        byte[] il;
        byte[] pdb;
        try
        {
            metadata = Convert.FromBase64String(metadataB64 ?? string.Empty);
            il = Convert.FromBase64String(ilB64 ?? string.Empty);
            pdb = string.IsNullOrEmpty(pdbB64)
                ? Array.Empty<byte>()
                : Convert.FromBase64String(pdbB64);
        }
        catch (FormatException)
        {
            return ErrorResponse(id, "Delta payload is not valid base64.");
        }
        if (!IsSupported())
        {
            return ErrorResponse(
                id,
                "Runtime metadata updates are not supported (System.Reflection.Metadata.MetadataUpdater.IsSupported is false). Launch a Debug build with DOTNET_MODIFIABLE_ASSEMBLIES=debug.");
        }
        Assembly? target = ResolveAssembly(moduleIdText, assemblyName);
        if (target is null)
        {
            return ErrorResponse(
                id,
                "No loaded assembly matched module_id '" + (moduleIdText ?? string.Empty)
                    + "' or assembly_name '" + (assemblyName ?? string.Empty) + "'.");
        }
        try
        {
            MetadataUpdater.ApplyUpdate(target, metadata, il, pdb);
        }
        catch (Exception error)
        {
            return ErrorResponse(id, error.GetType().Name + ": " + error.Message);
        }
        return JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["id"] = id,
            ["ok"] = true,
        });
    }

    private static Assembly? ResolveAssembly(string? moduleIdText, string? assemblyName)
    {
        Guid parsed = default;
        bool hasModuleId = !string.IsNullOrWhiteSpace(moduleIdText)
            && Guid.TryParse(moduleIdText, out parsed);
        Assembly? byName = null;
        foreach (Assembly assembly in AppDomain.CurrentDomain.GetAssemblies())
        {
            try
            {
                if (assembly.IsDynamic)
                {
                    continue;
                }
                if (hasModuleId)
                {
                    Module? module = assembly.ManifestModule;
                    if (module is not null && module.ModuleVersionId == parsed)
                    {
                        return assembly;
                    }
                }
                if (byName is null
                    && !string.IsNullOrEmpty(assemblyName)
                    && string.Equals(assembly.GetName().Name, assemblyName, StringComparison.Ordinal))
                {
                    byName = assembly;
                }
            }
            catch
            {
                // Skip assemblies that reject inspection.
            }
        }
        return byName;
    }

    private static bool IsSupported()
    {
        try
        {
            return MetadataUpdater.IsSupported;
        }
        catch
        {
            return false;
        }
    }

    private static string? OptionalString(JsonElement root, string propertyName)
    {
        if (!root.TryGetProperty(propertyName, out JsonElement element))
        {
            return null;
        }
        return element.ValueKind == JsonValueKind.String ? element.GetString() : null;
    }

    private static string ErrorResponse(JsonElement? id, string message)
    {
        return JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["id"] = id,
            ["ok"] = false,
            ["error"] = message,
        });
    }
}
