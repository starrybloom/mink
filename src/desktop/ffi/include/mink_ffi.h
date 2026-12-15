#ifndef MINK_FFI_H
#define MINK_FFI_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Runtime */

/* Returns runtime metadata as a newly allocated JSON string.
 * Free the result with mink_string_free(). */
char *mink_runtime_init(void);

/* Frees any string returned by the mink_* C API. NULL is a no-op. */
void mink_string_free(char *ptr);

/* Git */

/* Returns 1 when name is a valid git branch name, otherwise 0. */
int32_t mink_git_branch_is_valid(const char *name);

/* Returns "<short-oid> <subject>" as a newly allocated string, or NULL on
 * invalid input. Free the result with mink_string_free(). */
char *mink_git_commit_summary(const char *oid, const char *subject);

/* LSP */

/* Returns the language server command for language as a newly allocated
 * string, or NULL when unsupported. Free the result with mink_string_free(). */
char *mink_lsp_server_command(const char *language);

/* Plugins */

/* Returns the number of plugins bundled with the runtime. */
uint32_t mink_plugins_builtin_count(void);

#ifdef __cplusplus
}
#endif

#endif /* MINK_FFI_H */
