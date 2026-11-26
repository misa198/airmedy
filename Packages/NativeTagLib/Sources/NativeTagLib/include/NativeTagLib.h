#pragma once
#include <tag_c.h>
#ifdef __cplusplus
extern "C" {
#endif
int airmedy_set_picture(TagLib_File *file, const char *data, unsigned int size, const char *mime);
int airmedy_bit_depth(const TagLib_AudioProperties *properties);
const char *airmedy_codec(const TagLib_AudioProperties *properties);
#ifdef __cplusplus
}
#endif
