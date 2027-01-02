// MinkHotReloadDelta — computes real Roslyn EnC metadata/IL/PDB deltas for
// method-body edits and reports unsupported changes as structured rude edits.
//
// Input: JSON request from stdin (or a file path argument; "-" means stdin):
// {
//   "baseline_assembly_path": "/abs/path/App.dll",
//   "baseline_sources": [ { "file_path": "/abs/A.cs", "text": "..." } ],
//   "updated_sources": [ { "file_path": "/abs/A.cs", "text": "..." } ],
//   "references": [ "/abs/ref.dll" ],            // optional
//   "assembly_name": "App",                       // optional
//   "module_id": "<uuid>",                        // optional
//   "history": [ [ { "file_path": "...", "text": "..." } ] ], // optional: files
//                                                  // changed by each applied generation
//   "generation": 1
// }
//
// Output: one JSON object on stdout:
// {
//   "applied_deltas": [ {
//     "module_id": "<uuid>",
//     "assembly_name": "App",
//     "metadata_delta_b64": "...",
//     "il_delta_b64": "...",
//     "pdb_delta_b64": "...",
//     "line_updates_b64": "..."
//   } ],
//   "rude_edits": [ { "code": "ENC000x", "message": "...", "file": "...", "line": 1 } ],
//   "error": null
// }
//
// Rude edit codes:
//   ENC0001 unsupported edit / EmitDifference rejected the edit
//   ENC0002 type added, removed, reordered, or declaration changed
//   ENC0003 member added/removed or signature/modifiers changed
//   ENC0004 attribute change
//   ENC0005 source file added or removed
//   (compile errors keep their original compiler diagnostic id, e.g. CS1002)

using System.Collections.Immutable;
using System.Diagnostics;
using System.Globalization;
using System.Reflection;
using System.Reflection.Metadata;
using System.Reflection.Metadata.Ecma335;
using System.Reflection.PortableExecutable;
using System.Runtime.InteropServices;
using System.Runtime.Loader;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.CSharp;
using Microsoft.CodeAnalysis.CSharp.Syntax;
using Microsoft.CodeAnalysis.Emit;
using Microsoft.CodeAnalysis.Text;

internal static class Program
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.Never,
    };

    public static int Main(string[] args)
    {
        // Roslyn assemblies live in the sibling roslyn-language-server resource
        // directory; resolve them lazily before any Roslyn type is touched.
        AssemblyLoadContext.Default.Resolving += ResolveRoslynAssembly;
        string output;
        try
        {
            string raw = args.Length > 0 && args[0] != "-"
                ? File.ReadAllText(args[0])
                : Console.In.ReadToEnd();
            DeltaRequest? request;
            try
            {
                request = JsonSerializer.Deserialize<DeltaRequest>(raw, new JsonSerializerOptions
                {
                    PropertyNameCaseInsensitive = true,
                });
            }
            catch (JsonException error)
            {
                return WriteResponse(DeltaResponse.Failure("Invalid request JSON: " + error.Message));
            }
            if (request is null)
            {
                return WriteResponse(DeltaResponse.Failure("Request body is empty."));
            }
            DeltaResponse response = DeltaEngine.Run(request);
            output = JsonSerializer.Serialize(response, JsonOptions);
        }
        catch (Exception error)
        {
            output = JsonSerializer.Serialize(
                DeltaResponse.Failure(error.GetType().Name + ": " + error.Message),
                JsonOptions);
        }
        Console.Out.WriteLine(output);
        return 0;
    }

    private static int WriteResponse(DeltaResponse response)
    {
        Console.Out.WriteLine(JsonSerializer.Serialize(response, JsonOptions));
        return 0;
    }

    private static Assembly? ResolveRoslynAssembly(AssemblyLoadContext context, AssemblyName name)
    {
        if (string.IsNullOrEmpty(name.Name))
        {
            return null;
        }
        string fileName = name.Name + ".dll";
        foreach (string directory in RoslynCandidateDirectories())
        {
            string candidate = Path.Combine(directory, fileName);
            if (File.Exists(candidate))
            {
                return context.LoadFromAssemblyPath(candidate);
            }
        }
        return null;
    }

    private static IEnumerable<string> RoslynCandidateDirectories()
    {
        string? configured = Environment.GetEnvironmentVariable("MINK_ROSLYN_DIR");
        if (!string.IsNullOrEmpty(configured))
        {
            yield return configured;
        }
        string baseDir = AppContext.BaseDirectory;
        // Resources/hot-reload -> Resources/roslyn-language-server.
        yield return Path.GetFullPath(Path.Combine(baseDir, "..", "roslyn-language-server"));
        yield return baseDir;
    }
}

internal sealed class DeltaRequest
{
    [JsonPropertyName("baseline_assembly_path")]
    public string BaselineAssemblyPath { get; set; } = string.Empty;

    [JsonPropertyName("baseline_sources")]
    public List<SourceFile> BaselineSources { get; set; } = new();

    [JsonPropertyName("updated_sources")]
    public List<SourceFile> UpdatedSources { get; set; } = new();

    [JsonPropertyName("references")]
    public List<string>? References { get; set; }

    [JsonPropertyName("assembly_name")]
    public string? AssemblyName { get; set; }

    [JsonPropertyName("module_id")]
    public string? ModuleId { get; set; }

    [JsonPropertyName("history")]
    public List<List<SourceFile>>? History { get; set; }

    [JsonPropertyName("generation")]
    public int Generation { get; set; }
}

internal sealed class SourceFile
{
    [JsonPropertyName("file_path")]
    public string FilePath { get; set; } = string.Empty;

    [JsonPropertyName("text")]
    public string Text { get; set; } = string.Empty;
}

internal sealed class DeltaResponse
{
    [JsonPropertyName("applied_deltas")]
    public List<AppliedDelta> AppliedDeltas { get; set; } = new();

    [JsonPropertyName("rude_edits")]
    public List<RudeEdit> RudeEdits { get; set; } = new();

    [JsonPropertyName("error")]
    public string? Error { get; set; }

    public static DeltaResponse Failure(string message) => new() { Error = message };

    public static DeltaResponse Reject(List<RudeEdit> rudeEdits) => new() { RudeEdits = rudeEdits };
}

internal sealed class AppliedDelta
{
    [JsonPropertyName("module_id")]
    public string ModuleId { get; set; } = string.Empty;

    [JsonPropertyName("assembly_name")]
    public string AssemblyName { get; set; } = string.Empty;

    [JsonPropertyName("metadata_delta_b64")]
    public string MetadataDeltaB64 { get; set; } = string.Empty;

    [JsonPropertyName("il_delta_b64")]
    public string IlDeltaB64 { get; set; } = string.Empty;

    [JsonPropertyName("pdb_delta_b64")]
    public string PdbDeltaB64 { get; set; } = string.Empty;

    [JsonPropertyName("line_updates_b64")]
    public string LineUpdatesB64 { get; set; } = string.Empty;
}

internal sealed class RudeEdit
{
    [JsonPropertyName("code")]
    public string Code { get; set; } = string.Empty;

    [JsonPropertyName("message")]
    public string Message { get; set; } = string.Empty;

    [JsonPropertyName("file")]
    public string? File { get; set; }

    [JsonPropertyName("line")]
    public int? Line { get; set; }

    public static RudeEdit Create(string code, string message, SourceLocation location)
    {
        return new RudeEdit
        {
            Code = code,
            Message = message,
            File = location.File,
            Line = location.Line,
        };
    }
}

internal readonly record struct SourceLocation(string? File, int? Line);

internal sealed class BaselineInfo
{
    public string AssemblyName { get; init; } = string.Empty;
    public Guid ModuleVersionId { get; init; }
    public bool HasEntryPoint { get; init; }
    public int TargetFrameworkMajor { get; init; }
    public int TargetFrameworkMinor { get; init; }
}

internal sealed class BaselineDebugInfo : IDisposable
{
    private static readonly Guid LocalSlotMapKind = new("755f52a8-91c5-45be-b4b8-209571e552bd");
    private static readonly Guid LambdaAndClosureMapKind = new("a643004c-0240-496f-a783-30d64f4979de");
    private static readonly Guid StateMachineStateMapKind = new("8b78cd68-2ede-420b-980b-e15884b8aaa3");

    private readonly FileStream? _pdbStream;
    private readonly MetadataReaderProvider? _pdbProvider;
    private readonly MetadataReader? _pdbReader;
    private readonly FileStream? _peStream;
    private readonly PEReader? _peReader;

    private BaselineDebugInfo(
        FileStream? pdbStream,
        MetadataReaderProvider? pdbProvider,
        MetadataReader? pdbReader,
        FileStream? peStream,
        PEReader? peReader)
    {
        _pdbStream = pdbStream;
        _pdbProvider = pdbProvider;
        _pdbReader = pdbReader;
        _peStream = peStream;
        _peReader = peReader;
    }

    public static BaselineDebugInfo Open(string assemblyPath)
    {
        FileStream? pdbStream = null;
        MetadataReaderProvider? pdbProvider = null;
        MetadataReader? pdbReader = null;
        try
        {
            string pdbPath = Path.ChangeExtension(assemblyPath, ".pdb");
            if (File.Exists(pdbPath))
            {
                pdbStream = File.OpenRead(pdbPath);
                pdbProvider = MetadataReaderProvider.FromPortablePdbStream(pdbStream);
                pdbReader = pdbProvider.GetMetadataReader();
            }
        }
        catch
        {
            pdbProvider?.Dispose();
            pdbStream?.Dispose();
            pdbProvider = null;
            pdbStream = null;
            pdbReader = null;
        }

        FileStream? peStream = null;
        PEReader? peReader = null;
        try
        {
            peStream = File.OpenRead(assemblyPath);
            peReader = new PEReader(peStream);
        }
        catch
        {
            peReader?.Dispose();
            peStream?.Dispose();
            peReader = null;
            peStream = null;
        }
        return new BaselineDebugInfo(pdbStream, pdbProvider, pdbReader, peStream, peReader);
    }

    public bool HasPortablePdb => _pdbReader is not null;

    public EditAndContinueMethodDebugInformation GetDebugInfo(MethodDefinitionHandle methodHandle)
    {
        if (_pdbReader is not { } reader)
        {
            return EditAndContinueMethodDebugInformation.Create(default, default, default);
        }
        try
        {
            return EditAndContinueMethodDebugInformation.Create(
                GetCdiBytes(reader, methodHandle, LocalSlotMapKind),
                GetCdiBytes(reader, methodHandle, LambdaAndClosureMapKind),
                GetCdiBytes(reader, methodHandle, StateMachineStateMapKind));
        }
        catch (InvalidDataException)
        {
            throw;
        }
        catch (Exception error) when (error is BadImageFormatException or ArgumentException or InvalidOperationException)
        {
            throw new InvalidDataException(
                "Could not read baseline Edit and Continue debug information: " + error.Message,
                error);
        }
    }

    public StandaloneSignatureHandle GetLocalSignature(MethodDefinitionHandle methodHandle)
    {
        if (_pdbReader is { } reader)
        {
            try
            {
                return reader.GetMethodDebugInformation(methodHandle).LocalSignature;
            }
            catch (Exception error) when (error is BadImageFormatException or ArgumentException)
            {
                // Fall back to the PE method body below.
            }
        }
        if (_peReader is { } peReader)
        {
            try
            {
                MetadataReader metadata = peReader.GetMetadataReader();
                int row = MetadataTokens.GetRowNumber(methodHandle);
                if (row > 0 && row <= metadata.MethodDefinitions.Count)
                {
                    MethodDefinition method = metadata.GetMethodDefinition(
                        MetadataTokens.MethodDefinitionHandle(row));
                    if (method.RelativeVirtualAddress != 0)
                    {
                        return peReader.GetMethodBody(method.RelativeVirtualAddress).LocalSignature;
                    }
                }
            }
            catch (Exception error) when (error is BadImageFormatException or ArgumentException)
            {
                // Compiler-generated methods may not have a body or local signature.
            }
        }
        return default;
    }

    private static ImmutableArray<byte> GetCdiBytes(
        MetadataReader reader,
        MethodDefinitionHandle methodHandle,
        Guid kind)
    {
        foreach (CustomDebugInformationHandle handle in reader.GetCustomDebugInformation(methodHandle))
        {
            CustomDebugInformation information = reader.GetCustomDebugInformation(handle);
            if (reader.GetGuid(information.Kind) == kind)
            {
                return ImmutableArray.Create(reader.GetBlobBytes(information.Value));
            }
        }
        return default;
    }

    public void Dispose()
    {
        _pdbProvider?.Dispose();
        _pdbStream?.Dispose();
        _peReader?.Dispose();
        _peStream?.Dispose();
    }
}

internal sealed class DeltaEngine
{
    private const string RudeUnsupported = "ENC0001";
    private const string RudeTypeChanged = "ENC0002";
    private const string RudeMemberChanged = "ENC0003";
    private const string RudeAttributeChanged = "ENC0004";
    private const string RudeFileChanged = "ENC0005";

    public static DeltaResponse Run(DeltaRequest request)
    {
        if (string.IsNullOrWhiteSpace(request.BaselineAssemblyPath))
        {
            return DeltaResponse.Failure("baseline_assembly_path is required.");
        }
        if (!File.Exists(request.BaselineAssemblyPath))
        {
            return DeltaResponse.Failure(
                "Baseline assembly not found: " + request.BaselineAssemblyPath);
        }
        if (request.BaselineSources.Count == 0)
        {
            return DeltaResponse.Failure("baseline_sources must contain at least one file.");
        }

        BaselineInfo? info = ReadBaselineInfo(request.BaselineAssemblyPath, out string? baselineError);
        if (info is null)
        {
            return DeltaResponse.Failure(baselineError ?? "Could not read baseline assembly.");
        }
        if (!string.IsNullOrWhiteSpace(request.ModuleId))
        {
            if (!Guid.TryParse(request.ModuleId.Trim(), out Guid requestedModuleId))
            {
                return DeltaResponse.Failure("Invalid module_id: " + request.ModuleId);
            }
            if (requestedModuleId != info.ModuleVersionId)
            {
                return DeltaResponse.Failure(
                    $"module_id '{requestedModuleId:D}' does not match baseline assembly module version id '{info.ModuleVersionId:D}'.");
            }
        }

        Dictionary<string, SourceFile>? baselineByPath = IndexSources(
            request.BaselineSources, out string? baselineSourceError);
        if (baselineByPath is null)
        {
            return DeltaResponse.Failure(baselineSourceError ?? "Invalid baseline_sources.");
        }
        Dictionary<string, SourceFile>? updatedByPath = IndexSources(
            request.UpdatedSources, out string? updatedSourceError);
        if (updatedByPath is null)
        {
            return DeltaResponse.Failure(updatedSourceError ?? "Invalid updated_sources.");
        }

        var fileRudeEdits = new List<RudeEdit>();
        foreach (string path in baselineByPath.Keys)
        {
            if (!updatedByPath.ContainsKey(path))
            {
                fileRudeEdits.Add(new RudeEdit
                {
                    Code = RudeFileChanged,
                    Message = "Removing source files is not supported by hot reload.",
                    File = path,
                    Line = 1,
                });
            }
        }
        foreach (string path in updatedByPath.Keys)
        {
            if (!baselineByPath.ContainsKey(path))
            {
                fileRudeEdits.Add(new RudeEdit
                {
                    Code = RudeFileChanged,
                    Message = "Adding source files is not supported by hot reload.",
                    File = path,
                    Line = 1,
                });
            }
        }
        if (fileRudeEdits.Count > 0)
        {
            return DeltaResponse.Reject(fileRudeEdits);
        }

        List<MetadataReference>? references = BuildReferences(
            request.BaselineAssemblyPath,
            info,
            request.References,
            out string? referenceError);
        if (references is null)
        {
            return DeltaResponse.Failure(referenceError ?? "Could not resolve references.");
        }

        OutputKind outputKind = info.HasEntryPoint
            ? OutputKind.ConsoleApplication
            : OutputKind.DynamicallyLinkedLibrary;
        var compilationOptions = new CSharpCompilationOptions(
            outputKind,
            allowUnsafe: true,
            optimizationLevel: OptimizationLevel.Debug,
            nullableContextOptions: NullableContextOptions.Enable);
        var parseOptions = new CSharpParseOptions(LanguageVersion.Preview);

        // The runtime applies deltas as a chain, so each generation must be
        // emitted on top of the previous one: replay what was already applied.
        var current = new Dictionary<string, SourceFile>(baselineByPath, StringComparer.Ordinal);
        CSharpCompilation Compile() => CSharpCompilation.Create(
            info.AssemblyName,
            request.BaselineSources.Select(
                file => ParseTree(current[NormalizePath(file.FilePath)], parseOptions)),
            references,
            compilationOptions);

        CSharpCompilation previousCompilation = Compile();
        List<RudeEdit> baselineErrors = CompilationErrors(previousCompilation);
        if (baselineErrors.Count > 0)
        {
            return DeltaResponse.Failure(
                "Baseline sources failed to compile: " + baselineErrors[0].Message);
        }

        using BaselineDebugInfo baselineDebugInfo = BaselineDebugInfo.Open(request.BaselineAssemblyPath);
        using ModuleMetadata module = ModuleMetadata.CreateFromFile(request.BaselineAssemblyPath);
        EmitBaseline baseline = EmitBaseline.CreateInitialBaseline(
            previousCompilation,
            module,
            debugInformationProvider: baselineDebugInfo.GetDebugInfo,
            localSignatureProvider: baselineDebugInfo.GetLocalSignature,
            hasPortableDebugInformation: baselineDebugInfo.HasPortablePdb);

        foreach (List<SourceFile> step in request.History ?? new List<List<SourceFile>>())
        {
            foreach (SourceFile file in step)
            {
                current[NormalizePath(file.FilePath)] = file;
            }
            CSharpCompilation applied = Compile();
            var replayEdits = new List<SemanticEdit>();
            var replayRudeEdits = new List<RudeEdit>();
            CompareModels(
                BuildModel(previousCompilation), BuildModel(applied), replayEdits, replayRudeEdits, null);
            if (replayRudeEdits.Count > 0)
            {
                return DeltaResponse.Failure("Could not replay an applied generation.");
            }
            if (replayEdits.Count > 0)
            {
                using var replayMetadata = new MemoryStream();
                using var replayIl = new MemoryStream();
                using var replayPdb = new MemoryStream();
                EmitDifferenceResult replayed = applied.EmitDifference(
                    baseline,
                    replayEdits,
                    isAddedSymbol: static _ => false,
                    replayMetadata,
                    replayIl,
                    replayPdb,
                    cancellationToken: default);
                if (!replayed.Success || replayed.Baseline is null)
                {
                    return DeltaResponse.Failure("Could not replay an applied generation.");
                }
                baseline = replayed.Baseline;
            }
            previousCompilation = applied;
        }

        foreach (SourceFile file in request.BaselineSources)
        {
            string key = NormalizePath(file.FilePath);
            current[key] = updatedByPath[key];
        }
        CSharpCompilation updatedCompilation = Compile();
        List<RudeEdit> updatedErrors = CompilationErrors(updatedCompilation);
        if (updatedErrors.Count > 0)
        {
            return DeltaResponse.Reject(updatedErrors);
        }

        var edits = new List<SemanticEdit>();
        var rudeEdits = new List<RudeEdit>();
        CompilationModel baselineModel = BuildModel(previousCompilation);
        CompilationModel updatedModel = BuildModel(updatedCompilation);
        var lineUpdates = new LineUpdateBuilder(request.BaselineAssemblyPath);
        CompareModels(baselineModel, updatedModel, edits, rudeEdits, lineUpdates);
        if (rudeEdits.Count > 0)
        {
            return DeltaResponse.Reject(rudeEdits);
        }
        if (edits.Count == 0 && !lineUpdates.HasUpdates)
        {
            return new DeltaResponse();
        }

        byte[] metadataBytes = Array.Empty<byte>();
        byte[] ilBytes = Array.Empty<byte>();
        byte[] pdbBytes = Array.Empty<byte>();
        if (edits.Count > 0)
        {
            using var metadataStream = new MemoryStream();
            using var ilStream = new MemoryStream();
            using var pdbStream = new MemoryStream();
            EmitDifferenceResult result;
            try
            {
                result = updatedCompilation.EmitDifference(
                    baseline,
                    edits,
                    isAddedSymbol: static _ => false,
                    metadataStream,
                    ilStream,
                    pdbStream,
                    cancellationToken: default);
            }
            catch (Exception error)
            {
                return DeltaResponse.Reject(new List<RudeEdit>
                {
                    new()
                    {
                        Code = RudeUnsupported,
                        Message = "Hot reload delta emission failed: " + error.Message,
                        File = null,
                        Line = null,
                    },
                });
            }
            if (!result.Success)
            {
                var emitRudeEdits = new List<RudeEdit>();
                foreach (Diagnostic diagnostic in result.Diagnostics)
                {
                    SourceLocation location = DiagnosticLocation(diagnostic);
                    emitRudeEdits.Add(RudeEdit.Create(
                        string.IsNullOrEmpty(diagnostic.Id) ? RudeUnsupported : diagnostic.Id,
                        diagnostic.GetMessage(CultureInfo.InvariantCulture),
                        location));
                }
                if (emitRudeEdits.Count == 0)
                {
                    emitRudeEdits.Add(new RudeEdit
                    {
                        Code = RudeUnsupported,
                        Message = "Hot reload delta emission rejected the edit.",
                        File = null,
                        Line = null,
                    });
                }
                return DeltaResponse.Reject(emitRudeEdits);
            }
            metadataBytes = metadataStream.ToArray();
            ilBytes = ilStream.ToArray();
            pdbBytes = pdbStream.ToArray();
        }

        string assemblyName = string.IsNullOrWhiteSpace(request.AssemblyName)
            ? info.AssemblyName
            : request.AssemblyName!;
        return new DeltaResponse
        {
            AppliedDeltas = new List<AppliedDelta>
            {
                new()
                {
                    ModuleId = info.ModuleVersionId.ToString("D"),
                    AssemblyName = assemblyName,
                    MetadataDeltaB64 = Convert.ToBase64String(metadataBytes),
                    IlDeltaB64 = Convert.ToBase64String(ilBytes),
                    PdbDeltaB64 = Convert.ToBase64String(pdbBytes),
                    LineUpdatesB64 = lineUpdates.EncodeBase64(),
                },
            },
        };
    }

    private static BaselineInfo? ReadBaselineInfo(string path, out string? error)
    {
        error = null;
        try
        {
            using FileStream stream = File.OpenRead(path);
            using var peReader = new PEReader(stream);
            if (!peReader.HasMetadata)
            {
                error = "Baseline file is not a managed assembly: " + path;
                return null;
            }
            MetadataReader reader = peReader.GetMetadataReader();
            if (!reader.IsAssembly)
            {
                error = "Baseline file contains no assembly manifest: " + path;
                return null;
            }
            string name = reader.GetString(reader.GetAssemblyDefinition().Name);
            Guid mvid = reader.GetGuid(reader.GetModuleDefinition().Mvid);
            bool hasEntryPoint = peReader.PEHeaders.CorHeader?.EntryPointTokenOrRelativeVirtualAddress != 0;
            (int major, int minor) = ReadTargetFramework(reader);
            if (major == 0)
            {
                (major, minor) = InferFrameworkVersionFromReferences(reader);
            }
            return new BaselineInfo
            {
                AssemblyName = name,
                ModuleVersionId = mvid,
                HasEntryPoint = hasEntryPoint,
                TargetFrameworkMajor = major,
                TargetFrameworkMinor = minor,
            };
        }
        catch (Exception exception)
        {
            error = "Could not read baseline assembly: " + exception.Message;
            return null;
        }
    }

    private static (int Major, int Minor) ReadTargetFramework(MetadataReader reader)
    {
        foreach (CustomAttributeHandle handle in reader.GetAssemblyDefinition().GetCustomAttributes())
        {
            CustomAttribute attribute = reader.GetCustomAttribute(handle);
            EntityHandle constructor = attribute.Constructor;
            if (constructor.Kind != HandleKind.MemberReference)
            {
                continue;
            }
            MemberReference member = reader.GetMemberReference((MemberReferenceHandle)constructor);
            if (member.Parent.Kind != HandleKind.TypeReference)
            {
                continue;
            }
            TypeReference type = reader.GetTypeReference((TypeReferenceHandle)member.Parent);
            if (reader.GetString(type.Name) != "TargetFrameworkAttribute")
            {
                continue;
            }
            try
            {
                BlobReader blob = reader.GetBlobReader(attribute.Value);
                blob.ReadUInt16();
                string? framework = blob.ReadSerializedString();
                if (framework is null)
                {
                    continue;
                }
                int marker = framework.IndexOf("Version=v", StringComparison.Ordinal);
                if (marker < 0)
                {
                    continue;
                }
                string versionText = framework[(marker + "Version=v".Length)..];
                string[] parts = versionText.Split('.');
                if (parts.Length >= 1
                    && int.TryParse(parts[0], NumberStyles.None, CultureInfo.InvariantCulture, out int major))
                {
                    int minor = 0;
                    if (parts.Length >= 2)
                    {
                        int.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out minor);
                    }
                    return (major, minor);
                }
            }
            catch
            {
                // Ignore malformed framework attributes and fall back to references.
            }
        }
        return (0, 0);
    }

    private static (int Major, int Minor) InferFrameworkVersionFromReferences(MetadataReader reader)
    {
        foreach (AssemblyReferenceHandle handle in reader.AssemblyReferences)
        {
            AssemblyReference reference = reader.GetAssemblyReference(handle);
            if (reader.GetString(reference.Name) == "System.Runtime")
            {
                return (reference.Version.Major, reference.Version.Minor);
            }
        }
        return (0, 0);
    }

    private static Dictionary<string, SourceFile>? IndexSources(
        List<SourceFile> sources,
        out string? error)
    {
        error = null;
        var map = new Dictionary<string, SourceFile>(StringComparer.Ordinal);
        foreach (SourceFile source in sources)
        {
            if (string.IsNullOrWhiteSpace(source.FilePath))
            {
                error = "Every source entry must include file_path.";
                return null;
            }
            string key = NormalizePath(source.FilePath);
            if (map.ContainsKey(key))
            {
                error = "Duplicate source file path: " + source.FilePath;
                return null;
            }
            map[key] = source;
        }
        return map;
    }

    private static string NormalizePath(string path)
    {
        try
        {
            return Path.GetFullPath(path);
        }
        catch
        {
            return path.Trim();
        }
    }

    private static List<MetadataReference>? BuildReferences(
        string baselineAssemblyPath,
        BaselineInfo baselineInfo,
        List<string>? explicitReferences,
        out string? error)
    {
        error = null;
        var references = new List<MetadataReference>();
        var seenPaths = new HashSet<string>(StringComparer.Ordinal);
        string baselineFullPath = NormalizePath(baselineAssemblyPath);
        string? baselineDirectory = Path.GetDirectoryName(baselineFullPath);

        if (explicitReferences is { Count: > 0 })
        {
            foreach (string rawPath in explicitReferences)
            {
                if (string.IsNullOrWhiteSpace(rawPath))
                {
                    continue;
                }
                string fullPath = NormalizePath(rawPath);
                if (!File.Exists(fullPath))
                {
                    error = "Reference assembly not found: " + rawPath;
                    return null;
                }
                if (!seenPaths.Add(fullPath))
                {
                    continue;
                }
                try
                {
                    references.Add(MetadataReference.CreateFromFile(fullPath));
                }
                catch (Exception exception)
                {
                    error = $"Invalid reference '{rawPath}': {exception.Message}";
                    return null;
                }
            }
            return references;
        }

        void AddFile(string path)
        {
            string fullPath = NormalizePath(path);
            if (!File.Exists(fullPath) || !seenPaths.Add(fullPath))
            {
                return;
            }
            if (string.Equals(fullPath, baselineFullPath, StringComparison.Ordinal))
            {
                return;
            }
            try
            {
                references.Add(MetadataReference.CreateFromFile(fullPath));
            }
            catch
            {
                // Ignore non-managed files in reference/runtime directories.
            }
        }

        // EmitDifference requires reference assembly identities to match the
        // baseline module. Prefer the targeting pack / runtime matching the
        // baseline's target framework rather than this tool's own runtime.
        string? frameworkDir = FindFrameworkReferenceDirectory(
            baselineInfo.TargetFrameworkMajor,
            baselineInfo.TargetFrameworkMinor);
        string referenceDir = frameworkDir ?? RuntimeEnvironment.GetRuntimeDirectory();
        if (Directory.Exists(referenceDir))
        {
            foreach (string path in Directory.EnumerateFiles(referenceDir, "*.dll"))
            {
                AddFile(path);
            }
        }
        if (!string.IsNullOrEmpty(baselineDirectory) && Directory.Exists(baselineDirectory))
        {
            foreach (string path in Directory.EnumerateFiles(baselineDirectory, "*.dll"))
            {
                AddFile(path);
            }
        }
        return references;
    }

    private static string? FindFrameworkReferenceDirectory(int major, int minor)
    {
        if (major <= 0)
        {
            return null;
        }
        string tfm = $"net{major}.{(minor > 0 ? minor : 0)}";
        var roots = new List<string>();
        string? configuredRoot = Environment.GetEnvironmentVariable("DOTNET_ROOT");
        if (!string.IsNullOrEmpty(configuredRoot))
        {
            roots.Add(configuredRoot);
        }
        string? runtimeDir = Path.GetDirectoryName(Path.GetDirectoryName(
            Path.GetDirectoryName(RuntimeEnvironment.GetRuntimeDirectory().TrimEnd(Path.DirectorySeparatorChar))));
        if (!string.IsNullOrEmpty(runtimeDir) && !roots.Contains(runtimeDir, StringComparer.Ordinal))
        {
            roots.Add(runtimeDir);
        }

        var referencePacks = new List<(Version Version, string Path)>();
        foreach (string root in roots)
        {
            string packsRoot = Path.Combine(root, "packs", "Microsoft.NETCore.App.Ref");
            if (!Directory.Exists(packsRoot))
            {
                continue;
            }
            foreach (string versionDir in Directory.EnumerateDirectories(packsRoot))
            {
                if (!Version.TryParse(Path.GetFileName(versionDir), out Version? version)
                    || version.Major != major)
                {
                    continue;
                }
                string refDir = Path.Combine(versionDir, "ref", tfm);
                if (Directory.Exists(refDir))
                {
                    referencePacks.Add((version, refDir));
                }
            }
        }
        if (referencePacks.Count == 0)
        {
            string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string nugetRoot = Environment.GetEnvironmentVariable("NUGET_PACKAGES")
                ?? Path.Combine(userProfile, ".nuget", "packages");
            string refRoot = Path.Combine(nugetRoot, "microsoft.netcore.app.ref");
            if (Directory.Exists(refRoot))
            {
                foreach (string versionDir in Directory.EnumerateDirectories(refRoot))
                {
                    if (!Version.TryParse(Path.GetFileName(versionDir), out Version? version)
                        || version.Major != major)
                    {
                        continue;
                    }
                    string refDir = Path.Combine(versionDir, "ref", tfm);
                    if (Directory.Exists(refDir))
                    {
                        referencePacks.Add((version, refDir));
                    }
                }
            }
        }
        if (referencePacks.Count > 0)
        {
            referencePacks.Sort((left, right) => right.Version.CompareTo(left.Version));
            return referencePacks[0].Path;
        }

        var sharedRuntimes = new List<(Version Version, string Path)>();
        foreach (string root in roots)
        {
            string sharedRoot = Path.Combine(root, "shared", "Microsoft.NETCore.App");
            if (!Directory.Exists(sharedRoot))
            {
                continue;
            }
            foreach (string versionDir in Directory.EnumerateDirectories(sharedRoot))
            {
                if (Version.TryParse(Path.GetFileName(versionDir), out Version? version)
                    && version.Major == major)
                {
                    sharedRuntimes.Add((version, versionDir));
                }
            }
        }
        if (sharedRuntimes.Count > 0)
        {
            sharedRuntimes.Sort((left, right) => right.Version.CompareTo(left.Version));
            return sharedRuntimes[0].Path;
        }
        return null;
    }

    private static SyntaxTree ParseTree(SourceFile file, CSharpParseOptions parseOptions)
    {
        return CSharpSyntaxTree.ParseText(
            SourceText.From(file.Text, Encoding.UTF8),
            parseOptions,
            path: NormalizePath(file.FilePath));
    }

    private static List<RudeEdit> CompilationErrors(CSharpCompilation compilation)
    {
        var rudeEdits = new List<RudeEdit>();
        foreach (Diagnostic diagnostic in compilation.GetDiagnostics())
        {
            if (diagnostic.Severity != DiagnosticSeverity.Error)
            {
                continue;
            }
            SourceLocation location = DiagnosticLocation(diagnostic);
            rudeEdits.Add(RudeEdit.Create(
                diagnostic.Id,
                diagnostic.GetMessage(CultureInfo.InvariantCulture),
                location));
        }
        return rudeEdits;
    }

    private static SourceLocation DiagnosticLocation(Diagnostic diagnostic)
    {
        if (!diagnostic.Location.IsInSource)
        {
            return new SourceLocation(null, null);
        }
        FileLinePositionSpan span = diagnostic.Location.GetLineSpan();
        string? file = string.IsNullOrEmpty(span.Path) ? null : span.Path;
        return new SourceLocation(file, span.StartLinePosition.Line + 1);
    }

    // ---------------------------------------------------------------------
    // Declaration model and comparison
    // ---------------------------------------------------------------------

    private sealed class TypeEntry
    {
        public string Key { get; init; } = string.Empty;
        public List<string> Shells { get; } = new();
        public List<string> Attributes { get; } = new();
        public Dictionary<string, MethodEntry> Methods { get; } = new(StringComparer.Ordinal);
        public Dictionary<string, MemberEntry> Members { get; } = new(StringComparer.Ordinal);
        public List<string> MemberOrder { get; } = new();
        public SourceLocation Location { get; set; }
    }

    private sealed class MethodEntry
    {
        public required IMethodSymbol Symbol { get; init; }
        public required SyntaxNode Declaration { get; init; }
        public required string Header { get; init; }
        public required string Attributes { get; init; }
        public required string Body { get; init; }
        public required SourceLocation Location { get; init; }
        public required string DisplayName { get; init; }
        public required string? FilePath { get; init; }
        public required List<int> TokenLines { get; init; }
        public required int StartLine { get; init; }
        public required int EndLine { get; init; }
    }

    private sealed class MemberEntry
    {
        public required string Text { get; init; }
        public required SourceLocation Location { get; init; }
        public required string DisplayName { get; init; }
    }

    private sealed class CompilationModel
    {
        public Dictionary<string, TypeEntry> Types { get; } = new(StringComparer.Ordinal);
        public List<string> TypeOrder { get; } = new();
        public List<string> GlobalStatements { get; } = new();
        public SourceLocation? GlobalStatementLocation { get; set; }
    }

    private static CompilationModel BuildModel(CSharpCompilation compilation)
    {
        var model = new CompilationModel();
        foreach (SyntaxTree tree in compilation.SyntaxTrees)
        {
            SyntaxNode root = tree.GetRoot();
            SemanticModel semantic = compilation.GetSemanticModel(tree);
            if (root is CompilationUnitSyntax unit)
            {
                foreach (GlobalStatementSyntax global in unit.Members.OfType<GlobalStatementSyntax>())
                {
                    model.GlobalStatements.Add(TokenText(global));
                    model.GlobalStatementLocation ??= LocationOf(global);
                }
            }
            foreach (SyntaxNode node in root.DescendantNodes())
            {
                if (node is BaseTypeDeclarationSyntax typeDecl)
                {
                    AddTypeDeclaration(model, semantic, typeDecl);
                }
                else if (node is DelegateDeclarationSyntax delegateDecl)
                {
                    AddDelegateDeclaration(model, semantic, delegateDecl);
                }
            }
        }
        return model;
    }

    private static void AddTypeDeclaration(
        CompilationModel model,
        SemanticModel semantic,
        BaseTypeDeclarationSyntax decl)
    {
        if (semantic.GetDeclaredSymbol(decl) is not INamedTypeSymbol symbol)
        {
            return;
        }
        string key = TypeKey(symbol);
        if (!model.Types.TryGetValue(key, out TypeEntry? type))
        {
            type = new TypeEntry { Key = key, Location = LocationOf(decl) };
            model.Types[key] = type;
            model.TypeOrder.Add(key);
        }
        type.Shells.Add(TypeShell(decl));
        type.Attributes.Add(AttributesText(decl.AttributeLists));

        if (decl is EnumDeclarationSyntax enumDecl)
        {
            foreach (EnumMemberDeclarationSyntax member in enumDecl.Members)
            {
                string memberKey = "enum-member:" + member.Identifier.Text;
                type.Members[memberKey] = new MemberEntry
                {
                    Text = TokenText(member),
                    Location = LocationOf(member),
                    DisplayName = member.Identifier.Text,
                };
                type.MemberOrder.Add("member:" + memberKey);
            }
            return;
        }
        if (decl is not TypeDeclarationSyntax typeDecl)
        {
            return;
        }
        foreach (MemberDeclarationSyntax member in typeDecl.Members)
        {
            if (member is BaseTypeDeclarationSyntax or DelegateDeclarationSyntax)
            {
                // Nested types are visited separately and keyed by full name.
                continue;
            }
            if (member is MethodDeclarationSyntax methodDecl)
            {
                AddMethod(type, semantic, methodDecl);
            }
            else if (member is ConstructorDeclarationSyntax constructorDecl)
            {
                AddMethod(type, semantic, constructorDecl);
            }
            else
            {
                (string memberKey, string displayName) = DescribeMember(member);
                type.Members[memberKey] = new MemberEntry
                {
                    Text = TokenText(member),
                    Location = LocationOf(member),
                    DisplayName = displayName,
                };
                type.MemberOrder.Add("member:" + memberKey);
            }
        }
    }

    private static void AddDelegateDeclaration(
        CompilationModel model,
        SemanticModel semantic,
        DelegateDeclarationSyntax decl)
    {
        if (semantic.GetDeclaredSymbol(decl) is not INamedTypeSymbol symbol)
        {
            return;
        }
        string key = TypeKey(symbol);
        if (!model.Types.TryGetValue(key, out TypeEntry? type))
        {
            type = new TypeEntry { Key = key, Location = LocationOf(decl) };
            model.Types[key] = type;
            model.TypeOrder.Add(key);
        }
        type.Shells.Add(TokenText(decl.WithAttributeLists(default)));
        type.Attributes.Add(AttributesText(decl.AttributeLists));
    }

    private static void AddMethod(
        TypeEntry type,
        SemanticModel semantic,
        MemberDeclarationSyntax decl)
    {
        if (semantic.GetDeclaredSymbol(decl) is not IMethodSymbol symbol)
        {
            return;
        }
        string key = MethodKey(symbol);
        SourceLocation location = LocationOf(decl);
        List<int> tokenLines = decl
            .DescendantTokens(descendIntoTrivia: false)
            .Select(token => token.GetLocation().GetLineSpan().StartLinePosition.Line)
            .ToList();
        int startLine = tokenLines.Count > 0 ? tokenLines.Min() : (location.Line is int line ? line - 1 : 0);
        int endLine = tokenLines.Count > 0 ? tokenLines.Max() : startLine;
        var entry = new MethodEntry
        {
            Symbol = symbol,
            Declaration = decl,
            Header = MethodHeader(decl),
            Attributes = AttributesText(decl.AttributeLists),
            Body = MethodBody(decl),
            Location = location,
            DisplayName = MethodDisplayName(symbol),
            FilePath = string.IsNullOrEmpty(location.File) ? null : NormalizePath(location.File),
            TokenLines = tokenLines,
            StartLine = startLine,
            EndLine = endLine,
        };
        type.Methods[key] = entry;
        type.MemberOrder.Add("method:" + key);
    }

    private static string TypeKey(INamedTypeSymbol symbol)
    {
        var parts = new Stack<string>();
        for (INamedTypeSymbol? current = symbol; current is not null; current = current.ContainingType)
        {
            parts.Push(current.Name + (current.Arity > 0 ? "`" + current.Arity : string.Empty));
        }
        INamespaceSymbol? ns = symbol.ContainingNamespace;
        string nsName = ns is null || ns.IsGlobalNamespace ? string.Empty : ns.ToDisplayString();
        string nested = string.Join("+", parts);
        return nsName.Length == 0 ? nested : nsName + "." + nested;
    }

    private static string MethodKey(IMethodSymbol symbol)
    {
        string kind = symbol.MethodKind switch
        {
            MethodKind.Constructor => "ctor",
            MethodKind.StaticConstructor => "cctor",
            _ => "method",
        };
        string parameters = string.Join(";", symbol.Parameters.Select(parameter =>
        {
            string refKind = parameter.RefKind switch
            {
                RefKind.Ref => "ref",
                RefKind.Out => "out",
                RefKind.In => "in",
                RefKind.RefReadOnlyParameter => "refreadonly",
                _ => "value",
            };
            return refKind + ":" + parameter.Type.ToDisplayString(SymbolDisplayFormat.FullyQualifiedFormat)
                + (parameter.IsParams ? ":params" : string.Empty);
        }));
        string interfaces = string.Join(";", symbol.ExplicitInterfaceImplementations
            .Select(interfaceMethod =>
                interfaceMethod.ContainingType.ToDisplayString(SymbolDisplayFormat.FullyQualifiedFormat)
                + "." + interfaceMethod.Name));
        return $"{kind}:{interfaces}:{symbol.Name}`{symbol.Arity}({parameters})";
    }

    private static string MethodDisplayName(IMethodSymbol symbol)
    {
        string parameters = string.Join(", ", symbol.Parameters.Select(parameter => parameter.Type.Name));
        return symbol.MethodKind is MethodKind.Constructor or MethodKind.StaticConstructor
            ? symbol.ContainingType.Name + "(" + parameters + ")"
            : symbol.ContainingType.Name + "." + symbol.Name + "(" + parameters + ")";
    }

    private static (string Key, string DisplayName) DescribeMember(MemberDeclarationSyntax member)
    {
        switch (member)
        {
            case FieldDeclarationSyntax field:
            {
                string names = string.Join(",", field.Declaration.Variables.Select(v => v.Identifier.Text));
                return ("field:" + names, "field " + names);
            }
            case PropertyDeclarationSyntax property:
            {
                string explicitInterface = property.ExplicitInterfaceSpecifier is null
                    ? string.Empty
                    : TokenText(property.ExplicitInterfaceSpecifier) + ".";
                return (
                    "property:" + explicitInterface + property.Identifier.Text,
                    "property " + property.Identifier.Text);
            }
            case IndexerDeclarationSyntax indexer:
                return ("indexer:" + TokenText(indexer.ParameterList), "indexer");
            case EventFieldDeclarationSyntax eventField:
            {
                string names = string.Join(",", eventField.Declaration.Variables.Select(v => v.Identifier.Text));
                return ("event:" + names, "event " + names);
            }
            case EventDeclarationSyntax eventDecl:
                return ("event:" + eventDecl.Identifier.Text, "event " + eventDecl.Identifier.Text);
            case OperatorDeclarationSyntax op:
                return (
                    "operator:" + op.OperatorToken.Text + TokenText(op.ParameterList),
                    "operator " + op.OperatorToken.Text);
            case ConversionOperatorDeclarationSyntax conversion:
                return (
                    "conversion:" + conversion.ImplicitOrExplicitKeyword.Text + TokenText(conversion.ParameterList),
                    "conversion operator");
            case DestructorDeclarationSyntax destructor:
                return ("destructor", "destructor " + destructor.Identifier.Text);
            case IncompleteMemberSyntax:
                return ("incomplete", "incomplete member");
            default:
            {
                string text = TokenText(member);
                return ("other:" + text, member.Kind().ToString());
            }
        }
    }

    private static string TypeShell(BaseTypeDeclarationSyntax decl)
    {
        if (decl is TypeDeclarationSyntax typeDecl)
        {
            return TokenText(typeDecl.WithAttributeLists(default).WithMembers(default));
        }
        if (decl is EnumDeclarationSyntax enumDecl)
        {
            return TokenText(enumDecl.WithAttributeLists(default).WithMembers(default));
        }
        return TokenText(decl);
    }

    private static string MethodHeader(MemberDeclarationSyntax decl)
    {
        switch (decl)
        {
            case MethodDeclarationSyntax method:
                return TokenText(method
                    .WithAttributeLists(default)
                    .WithBody(null)
                    .WithExpressionBody(null)
                    .WithSemicolonToken(default));
            case ConstructorDeclarationSyntax constructor:
                return TokenText(constructor
                    .WithAttributeLists(default)
                    .WithBody(null)
                    .WithExpressionBody(null)
                    .WithSemicolonToken(default));
            default:
                return TokenText(decl);
        }
    }

    private static string MethodBody(MemberDeclarationSyntax decl)
    {
        SyntaxNode? body = decl switch
        {
            MethodDeclarationSyntax method => (SyntaxNode?)method.Body ?? method.ExpressionBody,
            ConstructorDeclarationSyntax constructor => (SyntaxNode?)constructor.Body ?? constructor.ExpressionBody,
            _ => null,
        };
        return body is null ? string.Empty : TokenText(body);
    }

    private static string AttributesText(SyntaxList<AttributeListSyntax> lists)
    {
        if (lists.Count == 0)
        {
            return string.Empty;
        }
        var builder = new StringBuilder();
        foreach (AttributeListSyntax list in lists)
        {
            AppendTokens(builder, list);
        }
        return builder.ToString();
    }

    private static string TokenText(SyntaxNode? node)
    {
        if (node is null)
        {
            return string.Empty;
        }
        var builder = new StringBuilder();
        AppendTokens(builder, node);
        return builder.ToString();
    }

    private static void AppendTokens(StringBuilder builder, SyntaxNode node)
    {
        foreach (SyntaxToken token in node.DescendantTokens(descendIntoTrivia: false))
        {
            AppendToken(builder, token);
        }
    }

    private static void AppendToken(StringBuilder builder, SyntaxToken token)
    {
        if (builder.Length > 0)
        {
            builder.Append('\u001f');
        }
        builder.Append(token.Text);
    }

    private static SourceLocation LocationOf(SyntaxNode node)
    {
        FileLinePositionSpan span = node.GetLocation().GetLineSpan();
        string? file = string.IsNullOrEmpty(span.Path) ? null : span.Path;
        return new SourceLocation(file, span.StartLinePosition.Line + 1);
    }

    private static void CompareModels(
        CompilationModel baseline,
        CompilationModel updated,
        List<SemanticEdit> edits,
        List<RudeEdit> rudeEdits,
        LineUpdateBuilder? lineUpdates)
    {
        CompareGlobalStatements(baseline, updated, rudeEdits);

        foreach (string key in baseline.TypeOrder)
        {
            TypeEntry oldType = baseline.Types[key];
            if (!updated.Types.TryGetValue(key, out TypeEntry? newType))
            {
                rudeEdits.Add(new RudeEdit
                {
                    Code = RudeTypeChanged,
                    Message = $"Removing type '{key}' is not supported by hot reload.",
                    File = oldType.Location.File,
                    Line = oldType.Location.Line,
                });
                continue;
            }
            CompareType(oldType, newType, edits, rudeEdits, lineUpdates);
        }
        foreach (string key in updated.TypeOrder)
        {
            if (!baseline.Types.ContainsKey(key))
            {
                TypeEntry newType = updated.Types[key];
                rudeEdits.Add(new RudeEdit
                {
                    Code = RudeTypeChanged,
                    Message = $"Adding type '{key}' is not supported by hot reload.",
                    File = newType.Location.File,
                    Line = newType.Location.Line,
                });
            }
        }
        if (baseline.TypeOrder.Count == updated.TypeOrder.Count
            && !baseline.TypeOrder.SequenceEqual(updated.TypeOrder, StringComparer.Ordinal)
            && new HashSet<string>(baseline.TypeOrder, StringComparer.Ordinal)
                .SetEquals(updated.TypeOrder))
        {
            TypeEntry first = updated.Types[updated.TypeOrder[0]];
            rudeEdits.Add(new RudeEdit
            {
                Code = RudeTypeChanged,
                Message = "Reordering type declarations is not supported by hot reload.",
                File = first.Location.File,
                Line = first.Location.Line,
            });
        }
    }

    private static void CompareGlobalStatements(
        CompilationModel baseline,
        CompilationModel updated,
        List<RudeEdit> rudeEdits)
    {
        if (baseline.GlobalStatements.SequenceEqual(updated.GlobalStatements, StringComparer.Ordinal))
        {
            return;
        }
        SourceLocation location = updated.GlobalStatementLocation
            ?? baseline.GlobalStatementLocation
            ?? new SourceLocation(null, null);
        rudeEdits.Add(RudeEdit.Create(
            RudeUnsupported,
            "Editing top-level statements is not supported by hot reload.",
            location));
    }

    private static void CompareType(
        TypeEntry oldType,
        TypeEntry newType,
        List<SemanticEdit> edits,
        List<RudeEdit> rudeEdits,
        LineUpdateBuilder? lineUpdates)
    {
        if (!oldType.Attributes.OrderBy(text => text, StringComparer.Ordinal)
            .SequenceEqual(newType.Attributes.OrderBy(text => text, StringComparer.Ordinal), StringComparer.Ordinal))
        {
            rudeEdits.Add(new RudeEdit
            {
                Code = RudeAttributeChanged,
                Message = $"Changing attributes on type '{oldType.Key}' is not supported by hot reload.",
                File = newType.Location.File,
                Line = newType.Location.Line,
            });
        }
        if (!oldType.Shells.OrderBy(text => text, StringComparer.Ordinal)
            .SequenceEqual(newType.Shells.OrderBy(text => text, StringComparer.Ordinal), StringComparer.Ordinal))
        {
            rudeEdits.Add(new RudeEdit
            {
                Code = RudeTypeChanged,
                Message = $"Changing the declaration of type '{oldType.Key}' (base types, modifiers, or type parameters) is not supported by hot reload.",
                File = newType.Location.File,
                Line = newType.Location.Line,
            });
        }

        CompareMemberMaps(oldType, newType, rudeEdits);
        CompareMethods(oldType, newType, edits, rudeEdits, lineUpdates);

        if (oldType.MemberOrder.SequenceEqual(newType.MemberOrder, StringComparer.Ordinal))
        {
            return;
        }
        var oldKeys = new HashSet<string>(oldType.MemberOrder, StringComparer.Ordinal);
        var newKeys = new HashSet<string>(newType.MemberOrder, StringComparer.Ordinal);
        if (oldKeys.SetEquals(newKeys))
        {
            rudeEdits.Add(new RudeEdit
            {
                Code = RudeTypeChanged,
                Message = $"Reordering members of type '{oldType.Key}' is not supported by hot reload.",
                File = newType.Location.File,
                Line = newType.Location.Line,
            });
        }
    }

    private static int? ConstantLineOffset(List<int> oldLines, List<int> newLines)
    {
        if (oldLines.Count != newLines.Count)
        {
            return null;
        }
        if (oldLines.Count == 0)
        {
            return 0;
        }
        int offset = newLines[0] - oldLines[0];
        for (int i = 1; i < oldLines.Count; i++)
        {
            if (newLines[i] - oldLines[i] != offset)
            {
                return null;
            }
        }
        return offset;
    }

    private static void CompareMemberMaps(
        TypeEntry oldType,
        TypeEntry newType,
        List<RudeEdit> rudeEdits)
    {
        foreach (KeyValuePair<string, MemberEntry> pair in oldType.Members)
        {
            if (!newType.Members.TryGetValue(pair.Key, out MemberEntry? newMember))
            {
                MemberEntry oldMember = pair.Value;
                rudeEdits.Add(new RudeEdit
                {
                    Code = RudeMemberChanged,
                    Message = $"Removing or renaming {oldMember.DisplayName} from '{oldType.Key}' is not supported by hot reload.",
                    File = oldMember.Location.File,
                    Line = oldMember.Location.Line,
                });
                continue;
            }
            if (!string.Equals(pair.Value.Text, newMember.Text, StringComparison.Ordinal))
            {
                rudeEdits.Add(new RudeEdit
                {
                    Code = RudeMemberChanged,
                    Message = $"Changing {newMember.DisplayName} in '{oldType.Key}' is not supported by hot reload.",
                    File = newMember.Location.File,
                    Line = newMember.Location.Line,
                });
            }
        }
        foreach (KeyValuePair<string, MemberEntry> pair in newType.Members)
        {
            if (!oldType.Members.ContainsKey(pair.Key))
            {
                MemberEntry newMember = pair.Value;
                rudeEdits.Add(new RudeEdit
                {
                    Code = RudeMemberChanged,
                    Message = $"Adding {newMember.DisplayName} to '{oldType.Key}' is not supported by hot reload.",
                    File = newMember.Location.File,
                    Line = newMember.Location.Line,
                });
            }
        }
    }

    private static void CompareMethods(
        TypeEntry oldType,
        TypeEntry newType,
        List<SemanticEdit> edits,
        List<RudeEdit> rudeEdits,
        LineUpdateBuilder? lineUpdates)
    {
        foreach (KeyValuePair<string, MethodEntry> pair in oldType.Methods)
        {
            MethodEntry oldMethod = pair.Value;
            if (!newType.Methods.TryGetValue(pair.Key, out MethodEntry? newMethod))
            {
                rudeEdits.Add(new RudeEdit
                {
                    Code = RudeMemberChanged,
                    Message = $"Removing, renaming, or changing the signature of {oldMethod.DisplayName} in '{oldType.Key}' is not supported by hot reload.",
                    File = oldMethod.Location.File,
                    Line = oldMethod.Location.Line,
                });
                continue;
            }
            if (!string.Equals(oldMethod.Attributes, newMethod.Attributes, StringComparison.Ordinal))
            {
                rudeEdits.Add(new RudeEdit
                {
                    Code = RudeAttributeChanged,
                    Message = $"Changing attributes on {newMethod.DisplayName} in '{oldType.Key}' is not supported by hot reload.",
                    File = newMethod.Location.File,
                    Line = newMethod.Location.Line,
                });
                continue;
            }
            if (!string.Equals(oldMethod.Header, newMethod.Header, StringComparison.Ordinal))
            {
                rudeEdits.Add(new RudeEdit
                {
                    Code = RudeMemberChanged,
                    Message = $"Changing the signature or modifiers of {newMethod.DisplayName} in '{oldType.Key}' is not supported by hot reload.",
                    File = newMethod.Location.File,
                    Line = newMethod.Location.Line,
                });
                continue;
            }
            if (string.Equals(oldMethod.Body, newMethod.Body, StringComparison.Ordinal))
            {
                bool sameFile = string.Equals(oldMethod.FilePath, newMethod.FilePath, StringComparison.Ordinal);
                int? constantOffset = sameFile
                    && oldMethod.TokenLines.Count == newMethod.TokenLines.Count
                    ? ConstantLineOffset(oldMethod.TokenLines, newMethod.TokenLines)
                    : null;
                if (constantOffset is int offset)
                {
                    if (offset != 0
                        && lineUpdates is not null
                        && newMethod.FilePath is not null)
                    {
                        lineUpdates.AddShiftedBlock(
                            newMethod.FilePath,
                            oldMethod.StartLine,
                            oldMethod.EndLine,
                            oldMethod.StartLine + offset);
                    }
                    continue;
                }
                // Lines moved unevenly inside the method (for example a blank
                // line or comment added): emit it in the delta so the new PDB has
                // its sequence points even when the IL tokens are unchanged.
            }
            AddMethodUpdateEdit(edits, oldMethod, newMethod);
        }
        foreach (KeyValuePair<string, MethodEntry> pair in newType.Methods)
        {
            if (!oldType.Methods.ContainsKey(pair.Key))
            {
                MethodEntry newMethod = pair.Value;
                rudeEdits.Add(new RudeEdit
                {
                    Code = RudeMemberChanged,
                    Message = $"Adding {newMethod.DisplayName} to '{oldType.Key}' is not supported by hot reload.",
                    File = newMethod.Location.File,
                    Line = newMethod.Location.Line,
                });
            }
        }
    }

    private static void AddMethodUpdateEdit(
        List<SemanticEdit> edits,
        MethodEntry oldMethod,
        MethodEntry newMethod)
    {
        Func<SyntaxNode, SyntaxNode?> syntaxMap = BuildSyntaxMap(
            oldMethod.Declaration,
            newMethod.Declaration);
        edits.Add(new SemanticEdit(
            SemanticEditKind.Update,
            oldMethod.Symbol,
            newMethod.Symbol,
            syntaxMap,
            runtimeRudeEdit: null,
            instrumentation: default));
    }

    private static Func<SyntaxNode, SyntaxNode?> BuildSyntaxMap(
        SyntaxNode oldDeclaration,
        SyntaxNode newDeclaration)
    {
        var reverse = new Dictionary<SyntaxNode, SyntaxNode>();
        MatchSyntaxTrees(oldDeclaration, newDeclaration, reverse);
        return newNode => reverse.TryGetValue(newNode, out SyntaxNode? oldNode) ? oldNode : null;
    }

    private static void MatchSyntaxTrees(
        SyntaxNode oldNode,
        SyntaxNode newNode,
        Dictionary<SyntaxNode, SyntaxNode> reverse)
    {
        if (oldNode.RawKind != newNode.RawKind)
        {
            return;
        }
        reverse[newNode] = oldNode;
        List<SyntaxNode> oldChildren = oldNode.ChildNodes().ToList();
        List<SyntaxNode> newChildren = newNode.ChildNodes().ToList();
        if (oldChildren.Count == 0 || newChildren.Count == 0)
        {
            return;
        }
        int oldCount = oldChildren.Count;
        int newCount = newChildren.Count;
        var bonus = new int[oldCount, newCount];
        for (int i = 0; i < oldCount; i++)
        {
            for (int j = 0; j < newCount; j++)
            {
                if (oldChildren[i].RawKind != newChildren[j].RawKind)
                {
                    continue;
                }
                bonus[i, j] = SyntaxFactory.AreEquivalent(oldChildren[i], newChildren[j], topLevel: false)
                    ? 1000
                    : 1;
            }
        }
        var score = new int[oldCount + 1, newCount + 1];
        for (int i = oldCount - 1; i >= 0; i--)
        {
            for (int j = newCount - 1; j >= 0; j--)
            {
                int best = Math.Max(score[i + 1, j], score[i, j + 1]);
                if (bonus[i, j] > 0)
                {
                    best = Math.Max(best, bonus[i, j] + score[i + 1, j + 1]);
                }
                score[i, j] = best;
            }
        }
        int oldIndex = 0;
        int newIndex = 0;
        while (oldIndex < oldCount && newIndex < newCount)
        {
            int pairBonus = bonus[oldIndex, newIndex];
            if (pairBonus > 0 && score[oldIndex, newIndex] == pairBonus + score[oldIndex + 1, newIndex + 1])
            {
                MatchSyntaxTrees(oldChildren[oldIndex], newChildren[newIndex], reverse);
                oldIndex++;
                newIndex++;
            }
            else if (score[oldIndex + 1, newIndex] >= score[oldIndex, newIndex + 1])
            {
                oldIndex++;
            }
            else
            {
                newIndex++;
            }
        }
    }

    private sealed class LineUpdateBuilder
    {
        private sealed record LineBlock(int OldStart, int OldEnd, int NewStart);

        private readonly Dictionary<string, string> _pdbPaths;
        private readonly Dictionary<string, List<LineBlock>> _blocks = new(StringComparer.Ordinal);

        public LineUpdateBuilder(string baselineAssemblyPath)
        {
            _pdbPaths = ReadPdbDocumentPaths(baselineAssemblyPath);
        }

        public bool HasUpdates => _blocks.Values.Any(blocks => blocks.Count > 0);

        public void AddShiftedBlock(string normalizedPath, int oldStart, int oldEnd, int newStart)
        {
            if (oldEnd < oldStart)
            {
                return;
            }
            string path = _pdbPaths.TryGetValue(normalizedPath, out string? pdbPath)
                ? pdbPath
                : normalizedPath;
            if (!_blocks.TryGetValue(path, out List<LineBlock>? blocks))
            {
                blocks = new List<LineBlock>();
                _blocks[path] = blocks;
            }
            blocks.Add(new LineBlock(oldStart, oldEnd, newStart));
        }

        public string EncodeBase64()
        {
            using var stream = new MemoryStream();
            using var writer = new BinaryWriter(stream, Encoding.UTF8, leaveOpen: true);
            List<string> paths = _blocks.Keys
                .Where(path => _blocks[path].Count > 0)
                .OrderBy(path => path, StringComparer.Ordinal)
                .ToList();
            writer.Write((uint)paths.Count);
            foreach (string path in paths)
            {
                byte[] pathBytes = Encoding.UTF8.GetBytes(path);
                writer.Write((uint)pathBytes.Length);
                writer.Write(pathBytes);
                List<LineBlock> blocks = _blocks[path]
                    .OrderBy(block => block.OldStart)
                    .ToList();
                var pairs = new List<(int NewLine, int OldLine)>(blocks.Count * 2);
                foreach (LineBlock block in blocks)
                {
                    pairs.Add((block.NewStart, block.OldStart));
                    // An equal pair ends the shifted block (oldEnd + 1 is the first
                    // zero-based line after the block).
                    int boundary = block.OldEnd + 1;
                    pairs.Add((boundary, boundary));
                }
                writer.Write((uint)pairs.Count);
                foreach ((int newLine, int oldLine) in pairs)
                {
                    writer.Write(newLine);
                    writer.Write(oldLine);
                }
            }
            writer.Flush();
            return Convert.ToBase64String(stream.ToArray());
        }

        private static Dictionary<string, string> ReadPdbDocumentPaths(string assemblyPath)
        {
            var paths = new Dictionary<string, string>(StringComparer.Ordinal);
            try
            {
                string pdbPath = Path.ChangeExtension(assemblyPath, ".pdb");
                if (!File.Exists(pdbPath))
                {
                    return paths;
                }
                using FileStream stream = File.OpenRead(pdbPath);
                using MetadataReaderProvider provider = MetadataReaderProvider.FromPortablePdbStream(stream);
                MetadataReader reader = provider.GetMetadataReader();
                foreach (DocumentHandle handle in reader.Documents)
                {
                    System.Reflection.Metadata.Document document = reader.GetDocument(handle);
                    string documentName = reader.GetString(document.Name);
                    if (string.IsNullOrWhiteSpace(documentName))
                    {
                        continue;
                    }
                    string normalized = NormalizePath(documentName);
                    paths.TryAdd(normalized, documentName);
                }
            }
            catch
            {
                // A missing or unreadable PDB falls back to the normalized source paths.
            }
            return paths;
        }
    }
}
