#import <AudioToolbox/AudioToolbox.h>
#import <pthread.h>
#import <stdatomic.h>

// A bounded 4 s ring queue (100 x 40 ms): tolerates connection bursts without dropping speech.
#define DV_MIC_RING_FRAMES 100
static AudioQueueRef mic;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static uint8_t frames[DV_MIC_RING_FRAMES][1920];
static unsigned head, count, partial;
static bool failed;

static void capture(void *ctx, AudioQueueRef queue, AudioQueueBufferRef buffer,
                    const AudioTimeStamp *time, UInt32 packets,
                    const AudioStreamPacketDescription *descriptions) {
    pthread_mutex_lock(&lock);
    const uint8_t *src = buffer->mAudioData;
    size_t left = buffer->mAudioDataByteSize;
    while (left && count < DV_MIC_RING_FRAMES) {
        size_t n = MIN(left, sizeof frames[0] - partial);
        memcpy(frames[(head + count) % DV_MIC_RING_FRAMES] + partial, src, n);
        src += n;
        left -= n;
        partial += n;
        if (partial == sizeof frames[0]) {
            partial = 0;
            count++;
        }
    }
    if (left) failed = true;
    pthread_mutex_unlock(&lock);
    if (AudioQueueEnqueueBuffer(queue, buffer, 0, NULL)) {
        pthread_mutex_lock(&lock);
        failed = true;
        pthread_mutex_unlock(&lock);
    }
}

int dv_frame(uint8_t *out, size_t capacity) {
    pthread_mutex_lock(&lock);
    int result = 0;
    if (failed || capacity < sizeof frames[0]) result = -1;
    else if (count) {
        memcpy(out, frames[head], sizeof frames[0]);
        head = (head + 1) % DV_MIC_RING_FRAMES;
        count--;
        result = sizeof frames[0];
    }
    pthread_mutex_unlock(&lock);
    return result;
}

void dv_mic_stop(void) {
    if (!mic) return;
    AudioQueueDispose(mic, true);
    mic = NULL;
    memset(frames, 0, sizeof frames);
}

static const AudioStreamBasicDescription format = {
        .mSampleRate = 24000, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        .mBytesPerPacket = 2, .mFramesPerPacket = 1, .mBytesPerFrame = 2,
        .mChannelsPerFrame = 1, .mBitsPerChannel = 16
};

bool dv_mic_start(void) {
    head = count = partial = 0;
    failed = false;
    if (AudioQueueNewInput(&format, capture, NULL, NULL, NULL, 0, &mic)) return false;
    for (int i = 0; i < 4; i++) {
        AudioQueueBufferRef buffer;
        if (AudioQueueAllocateBuffer(mic, sizeof frames[0], &buffer) ||
            AudioQueueEnqueueBuffer(mic, buffer, 0, NULL)) goto fail;
    }
    if (!AudioQueueStart(mic, NULL)) return true;
fail:
    dv_mic_stop();
    return false;
}

static AudioQueueRef output;
static atomic_int queuedBytes, queuedBuffers;

static void played(void *ctx, AudioQueueRef queue, AudioQueueBufferRef buffer) {
    atomic_fetch_sub(&queuedBytes, buffer->mAudioDataByteSize);
    atomic_fetch_sub(&queuedBuffers, 1);
    AudioQueueFreeBuffer(queue, buffer);
}

bool dv_speaker_open(void) {
    queuedBytes = queuedBuffers = 0;
    return !AudioQueueNewOutput(&format, played, NULL, NULL, NULL, 0, &output);
}

int dv_speaker_play(const uint8_t *data, size_t len) {
    if (!len || len % 2 || len > 192000 || queuedBuffers >= 512) return -1;
    int total = queuedBytes + (int)len;
    if (total > 192000) return -1;
    AudioQueueBufferRef buffer;
    if (AudioQueueAllocateBuffer(output, (UInt32)len, &buffer)) return -1;
    memcpy(buffer->mAudioData, data, len);
    buffer->mAudioDataByteSize = (UInt32)len;
    atomic_fetch_add(&queuedBytes, (int)len);
    atomic_fetch_add(&queuedBuffers, 1);
    if (AudioQueueEnqueueBuffer(output, buffer, 0, NULL) || AudioQueueStart(output, NULL)) return -1;
    return total;
}

void dv_speaker_close(void) {
    AudioQueueDispose(output, true);
    output = NULL;
}
