#include "NativeTagLib.h"
#include <audioproperties.h>
#include <flacproperties.h>
#include <apeproperties.h>
#include <wavpackproperties.h>
#include <wavproperties.h>
#include <aiffproperties.h>
#include <mp4properties.h>
#include <dsfproperties.h>
#include <dsdiffproperties.h>
#include <vorbisproperties.h>
#include <opusproperties.h>

int airmedy_bit_depth(const TagLib_AudioProperties *properties) {
    const auto p = reinterpret_cast<const TagLib::AudioProperties *>(properties);
    if (!p) return 0;
    if (auto v = dynamic_cast<const TagLib::FLAC::Properties *>(p)) return v->bitsPerSample();
    if (auto v = dynamic_cast<const TagLib::APE::Properties *>(p)) return v->bitsPerSample();
    if (auto v = dynamic_cast<const TagLib::WavPack::Properties *>(p)) return v->bitsPerSample();
    if (auto v = dynamic_cast<const TagLib::RIFF::WAV::Properties *>(p)) return v->bitsPerSample();
    if (auto v = dynamic_cast<const TagLib::RIFF::AIFF::Properties *>(p)) return v->bitsPerSample();
    if (auto v = dynamic_cast<const TagLib::MP4::Properties *>(p)) return v->bitsPerSample();
    if (auto v = dynamic_cast<const TagLib::DSF::Properties *>(p)) return v->bitsPerSample();
    if (auto v = dynamic_cast<const TagLib::DSDIFF::Properties *>(p)) return v->bitsPerSample();
    return 0;
}

const char *airmedy_codec(const TagLib_AudioProperties *properties) {
    const auto p = reinterpret_cast<const TagLib::AudioProperties *>(properties);
    if (auto v = dynamic_cast<const TagLib::MP4::Properties *>(p)) {
        switch (v->codec()) {
            case TagLib::MP4::Properties::AAC: return "aac";
            case TagLib::MP4::Properties::ALAC: return "alac";
            default: return "";
        }
    }
    if (dynamic_cast<const TagLib::Ogg::Vorbis::Properties *>(p)) return "vorbis";
    if (dynamic_cast<const TagLib::Ogg::Opus::Properties *>(p)) return "opus";
    if (dynamic_cast<const TagLib::DSF::Properties *>(p) || dynamic_cast<const TagLib::DSDIFF::Properties *>(p)) return "dsd";
    if (auto v = dynamic_cast<const TagLib::RIFF::WAV::Properties *>(p))
        return v->format() == 1 || v->format() == 3 ? "pcm" : "";
    if (auto v = dynamic_cast<const TagLib::RIFF::AIFF::Properties *>(p)) {
        const auto c = v->compressionType();
        return !v->isAiffC() || c.isEmpty() || c == "NONE" || c == "sowt" || c == "twos" || c == "fl32" || c == "fl64" ? "pcm" : "";
    }
    return "";
}

int airmedy_set_picture(TagLib_File *file, const char *data, unsigned int size, const char *mime) {
    TAGLIB_COMPLEX_PROPERTY_PICTURE(picture, data, size, "", mime, "Front Cover");
    return taglib_complex_property_set(file, "PICTURE", picture);
}
