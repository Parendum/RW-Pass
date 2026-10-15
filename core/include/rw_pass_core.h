#ifndef RW_PASS_CORE_H
#define RW_PASS_CORE_H
#ifdef __cplusplus
extern "C" {
#endif
/* UTF-8 NUL-terminated JSON in; caller owns input. Returned pointer must
 * be released exactly once with rw_free, which zeroes the response bytes. */
char *rw_call(const char *request_json);
void rw_free(char *response);
#ifdef __cplusplus
}
#endif
#endif
