#ifndef WET_SIGN_ENGINE_H
#define WET_SIGN_ENGINE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// UTF-8 paths. The caller owns the output buffer and the private working directory.
int32_t wet_sign_read_ipa_info(const char *ipa, char *plist, size_t capacity);
// Copies the app's highest-resolution primary PNG icon; returns its byte count, or 0 when unavailable.
int32_t wet_sign_read_ipa_icon(const char *ipa, char *icon, size_t capacity);
int32_t wet_sign_run(const char *ipa, const char *certificate, size_t profile_count,
                     const char *password, const char *bundle_id, const char *work, const char *output,
                     int32_t remove_unsupported_app_groups, char *failed_id, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif
