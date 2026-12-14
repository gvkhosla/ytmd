#ifndef YTMD_H
#define YTMD_H

/*
 * ytmd engine — C interface.
 *
 * One request document in, one response document out. Both are UTF-8 JSON.
 * Requests look like {"cmd":"list","library":"/Users/me/ytmd"}.
 * Responses look like {"ok":true,"data":{...}} or
 * {"ok":false,"error":{"code":"not_found","message":"...","next":[...]}}.
 *
 * Thread safety: every call opens its own database connection, so calls may be
 * made from any thread, but the caller should serialize writes.
 */

#ifdef __cplusplus
extern "C" {
#endif

/* Returns a newly allocated UTF-8 JSON response. Never null. Free with ytmd_free. */
char *ytmd_call(const char *request_json);

/* Releases a string returned by ytmd_call. Passing NULL is allowed. */
void ytmd_free(char *pointer);

/* Static engine version string (do not free). */
const char *ytmd_version(void);

#ifdef __cplusplus
}
#endif

#endif /* YTMD_H */
