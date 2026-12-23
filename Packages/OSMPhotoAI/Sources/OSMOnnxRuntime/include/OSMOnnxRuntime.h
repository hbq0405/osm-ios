#pragma once

#include <stddef.h>
#include <stdint.h>

/// The little of ONNX Runtime the app needs: models with one image in and one image out.
/// Its framework has no module map, so Swift cannot use it directly.
typedef struct OSMOnnxSession OSMOnnxSession;

/// Returns NULL and sets `error`, to be freed by the caller, when the model cannot be loaded.
/// The model has to stay in memory until the session is closed.
OSMOnnxSession *_Nullable osm_onnx_open(const void *_Nonnull model, size_t length, char *_Nullable *_Nonnull error);

/// Runs the model on `1 × 3 × height × width` values. `output` gets the same number times `factor` squared.
/// Returns NULL, or what went wrong, to be freed by the caller.
char *_Nullable osm_onnx_run(
    OSMOnnxSession *_Nonnull session, float *_Nonnull input, int64_t width, int64_t height, int64_t factor, float *_Nonnull output);

void osm_onnx_close(OSMOnnxSession *_Nonnull session);
