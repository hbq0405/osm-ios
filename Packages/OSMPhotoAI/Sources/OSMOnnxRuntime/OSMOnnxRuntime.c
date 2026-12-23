#include "OSMOnnxRuntime.h"

#include <onnxruntime/onnxruntime_c_api.h>
#include <stdlib.h>
#include <string.h>

struct OSMOnnxSession {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memory;
    char *inputName;
    char *outputName;
};

/// Takes over `status`.
static char *message(const OrtApi *api, OrtStatus *status) {
    if (!status) return NULL;
    char *text = strdup(api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    return text;
}

static char *open_session(OSMOnnxSession *s, const void *model, size_t length) {
    const OrtApi *api = s->api;
    char *error;
    if ((error = message(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "osm", &s->env)))) return error;
    OrtSessionOptions *options = NULL;
    if ((error = message(api, api->CreateSessionOptions(&options)))) return error;
    // Without the arena the memory of one piece is given back before the next.
    error = message(api, api->DisableCpuMemArena(options));
    // The model claims that its output is as large as its input, which must not be used to plan memory.
    if (!error) error = message(api, api->DisableMemPattern(options));
    if (!error) error = message(api, api->CreateSessionFromArray(s->env, model, length, options, &s->session));
    api->ReleaseSessionOptions(options);
    if (error) return error;
    if ((error = message(api, api->CreateCpuMemoryInfo(OrtDeviceAllocator, OrtMemTypeDefault, &s->memory)))) return error;
    OrtAllocator *allocator = NULL;
    if ((error = message(api, api->GetAllocatorWithDefaultOptions(&allocator)))) return error;
    if ((error = message(api, api->SessionGetInputName(s->session, 0, allocator, &s->inputName)))) return error;
    return message(api, api->SessionGetOutputName(s->session, 0, allocator, &s->outputName));
}

OSMOnnxSession *osm_onnx_open(const void *model, size_t length, char **error) {
    // Microsoft's builds report to Microsoft unless this is set before the first call into the library.
    setenv("ORT_DISABLE_TELEMETRY", "1", 1);
    *error = NULL;
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    OSMOnnxSession *s = calloc(1, sizeof(OSMOnnxSession));
    if (!api || !s) {
        free(s);
        *error = strdup("ONNX Runtime is not available");
        return NULL;
    }
    s->api = api;
    if ((*error = open_session(s, model, length))) {
        osm_onnx_close(s);
        return NULL;
    }
    return s;
}

char *osm_onnx_run(OSMOnnxSession *s, float *input, int64_t width, int64_t height, int64_t factor, float *output) {
    const OrtApi *api = s->api;
    const int64_t inputShape[] = {1, 3, height, width};
    const int64_t outputShape[] = {1, 3, height * factor, width * factor};
    const size_t inputBytes = (size_t)(3 * height * width) * sizeof(float);
    OrtValue *in = NULL, *out = NULL;
    char *error = message(api, api->CreateTensorWithDataAsOrtValue(
        s->memory, input, inputBytes, inputShape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in));
    if (!error) error = message(api, api->CreateTensorWithDataAsOrtValue(
        s->memory, output, inputBytes * (size_t)(factor * factor), outputShape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &out));
    if (!error) {
        const char *inputNames[] = {s->inputName}, *outputNames[] = {s->outputName};
        const OrtValue *inputs[] = {in};
        error = message(api, api->Run(s->session, NULL, inputNames, inputs, 1, outputNames, 1, &out));
    }
    if (in) api->ReleaseValue(in);
    if (out) api->ReleaseValue(out);
    return error;
}

void osm_onnx_close(OSMOnnxSession *s) {
    const OrtApi *api = s->api;
    OrtAllocator *allocator = NULL;
    if (!message(api, api->GetAllocatorWithDefaultOptions(&allocator))) {
        if (s->inputName) message(api, api->AllocatorFree(allocator, s->inputName));
        if (s->outputName) message(api, api->AllocatorFree(allocator, s->outputName));
    }
    if (s->memory) api->ReleaseMemoryInfo(s->memory);
    if (s->session) api->ReleaseSession(s->session);
    if (s->env) api->ReleaseEnv(s->env);
    free(s);
}
