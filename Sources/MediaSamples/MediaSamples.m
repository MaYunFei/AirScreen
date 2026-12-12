#import "MediaSamples.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreVideo/CoreVideo.h>

static CMBlockBufferRef copyBlock(NSData *bytes) {
    CMBlockBufferRef block = NULL;
    if (CMBlockBufferCreateWithMemoryBlock(NULL, NULL, bytes.length, NULL, NULL, 0,
                                          bytes.length, 0, &block)) return NULL;
    if (CMBlockBufferReplaceDataBytes(bytes.bytes, block, 0, bytes.length)) {
        CFRelease(block);
        return NULL;
    }
    return block;
}

@implementation ASMediaSamples {
    NSData *_sps, *_pps;
    CMVideoFormatDescriptionRef _videoFormat;
    CMAudioFormatDescriptionRef _audioFormat;
    uint8_t _codec;
}

- (void)dealloc {
    if (_videoFormat) CFRelease(_videoFormat);
    if (_audioFormat) CFRelease(_audioFormat);
}

static NSUInteger prefixSize(const uint8_t *p, NSUInteger length) {
    if (length >= 3 && p[0] == 0 && p[1] == 0) {
        if (p[2] == 1) return 3;
        if (length >= 4 && p[2] == 0 && p[3] == 1) return 4;
    }
    return 0;
}

- (CMSampleBufferRef)video:(NSData *)bytes at:(CMTime)time {
    const uint8_t *data = bytes.bytes;
    NSUInteger size = bytes.length;
    NSMutableData *sample = [NSMutableData dataWithCapacity:size];
    BOOL changed = NO, sync = NO, picture = NO;
    for (NSUInteger index = 0; index < size;) {
        NSUInteger prefix = prefixSize(data + index, size - index);
        if (!prefix) { index++; continue; }
        NSUInteger start = index + prefix;
        index = start;
        while (index < size && !prefixSize(data + index, size - index)) index++;
        if (index == start) continue;
        uint8_t type = data[start] & 31;
        NSUInteger count = index - start;
        if (type == 7 || type == 8) {
            NSData *parameter = [NSData dataWithBytes:data + start length:count];
            if (type == 7 && ![parameter isEqual:_sps]) { _sps = parameter; changed = YES; }
            if (type == 8 && ![parameter isEqual:_pps]) { _pps = parameter; changed = YES; }
        } else {
            uint32_t be = CFSwapInt32HostToBig((uint32_t)count);
            [sample appendBytes:&be length:4];
            [sample appendBytes:data + start length:count];
            if (type == 5) sync = YES;
            if (type == 1 || type == 5) picture = YES;
        }
    }
    if ((changed || !_videoFormat) && _sps && _pps) {
        const uint8_t *sets[] = {_sps.bytes, _pps.bytes};
        size_t lengths[] = {_sps.length, _pps.length};
        CMVideoFormatDescriptionRef format = NULL;
        if (CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, lengths, 4, &format)) return NULL;
        if (_videoFormat) CFRelease(_videoFormat);
        _videoFormat = format;
    }
    if (!_videoFormat || !picture) return NULL;
    CMBlockBufferRef block = copyBlock(sample);
    if (!block) return NULL;
    CMSampleTimingInfo timing = {kCMTimeInvalid, time, kCMTimeInvalid};
    size_t count = sample.length;
    CMSampleBufferRef buffer = NULL;
    OSStatus error = CMSampleBufferCreateReady(NULL, block, _videoFormat, 1, 1, &timing, 1, &count, &buffer);
    CFRelease(block);
    if (error) return NULL;
    if (!sync) {
        CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, true);
        CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0),
                             kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
    }
    return buffer;
}

static UInt32 opusFrames(NSData *bytes) {
    const uint8_t *p = bytes.bytes;
    if (!bytes.length) return 0;
    const uint8_t toc = p[0];
    unsigned n = (toc & 3) == 0 ? 1 : 2;
    if ((toc & 3) == 3) {
        if (bytes.length < 2) return 0;
        n = p[1] & 63;
    }
    const unsigned index = (toc >> 3) & 3;
    unsigned duration;
    if (toc & 0x80) duration = 120u << index;
    else if ((toc & 0x60) == 0x60) duration = (toc & 8) ? 960 : 480;
    else duration = index == 3 ? 2880 : (480u << index);
    return n * duration <= 5760 ? n * duration : 0;
}

- (CMSampleBufferRef)audio:(NSData *)bytes codec:(uint8_t)codec at:(CMTime)time {
    if (!bytes.length) return NULL;
    if (codec != _codec || !_audioFormat) {
        AudioStreamBasicDescription desc = {0};
        const BOOL isOpus = codec == 10 || codec == 11;
        desc.mSampleRate = (isOpus || codec == 6 || codec == 7) ? 48000 : 44100;
        desc.mChannelsPerFrame = (codec == 5 || codec == 7 || codec == 11) ? 1 : 2;
        uint8_t opus[] = {'O','p','u','s','H','e','a','d',1,(uint8_t)desc.mChannelsPerFrame,
                          0,0,0x80,0xbb,0,0,0,0,0};
        const uint8_t eld[] = {0xf8,0xe8,0x50,0x00}, lc[] = {(uint8_t)(desc.mSampleRate == 48000 ? 0x11 : 0x12),
            (uint8_t)((desc.mSampleRate == 48000 ? 0x80 : 0) | (desc.mChannelsPerFrame << 3))};
        const uint8_t alac[] = {0,0,1,0x60,0,16,40,10,14,2,0,255,0,0,0,0,0,0,0,0,0,0,0xac,0x44};
        const void *cookie = NULL;
        size_t length = 0;
        switch (codec) {
            case 1:
                desc.mFormatID = kAudioFormatLinearPCM;
                desc.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
                desc.mBitsPerChannel = 16;
                desc.mBytesPerPacket = desc.mBytesPerFrame = 4; desc.mFramesPerPacket = 1;
                break;
            case 2: desc.mFormatID = kAudioFormatAppleLossless; desc.mFramesPerPacket = 352;
                desc.mFormatFlags = kAppleLosslessFormatFlag_16BitSourceData; cookie = alac; length = sizeof(alac); break;
            case 10: case 11: desc.mFormatID = kAudioFormatOpus; cookie = opus; length = sizeof(opus); break;
            case 4: case 5: case 6: case 7: desc.mFormatID = kAudioFormatMPEG4AAC; desc.mFramesPerPacket = 1024; cookie = lc; length = sizeof(lc); break;
            case 8: desc.mFormatID = kAudioFormatMPEG4AAC_ELD; desc.mFramesPerPacket = 480; cookie = eld; length = sizeof(eld); break;
            default: return NULL;
        }
        // Core Audio expects the complete MPEG-4 ES descriptor as its magic
        // cookie. A bare AudioSpecificConfig produces a MOV with no AAC config.
        uint8_t descriptor[32] = {3, 0, 0, 1, 0, 4, 0, 0x40, 0x15};
        if (codec >= 4 && codec <= 8) {
            descriptor[1] = (uint8_t)(23 + length);
            descriptor[6] = (uint8_t)(15 + length);
            descriptor[20] = 5;
            descriptor[21] = (uint8_t)length;
            memcpy(descriptor + 22, cookie, length);
            descriptor[22 + length] = 6;
            descriptor[23 + length] = 1;
            descriptor[24 + length] = 2;
            cookie = descriptor;
            length += 25;
        }
        CMAudioFormatDescriptionRef format = NULL;
        if (CMAudioFormatDescriptionCreate(NULL, &desc, 0, NULL, length, cookie, NULL, &format)) return NULL;
        if (_audioFormat) CFRelease(_audioFormat);
        _audioFormat = format;
        _codec = codec;
    }
    CMBlockBufferRef block = copyBlock(bytes);
    if (!block) return NULL;
    UInt32 variableFrames = 0;
    if (codec == 10 || codec == 11) {
        variableFrames = opusFrames(bytes);
        if (!variableFrames) { CFRelease(block); return NULL; }
    }
    AudioStreamPacketDescription packet = {0, variableFrames, (UInt32)bytes.length};
    CMSampleBufferRef buffer = NULL;
    OSStatus error = CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, _audioFormat,
        codec == 1 ? bytes.length / 4 : 1, time, codec == 1 ? NULL : &packet, &buffer);
    CFRelease(block);
    return error ? NULL : buffer;
}
@end
