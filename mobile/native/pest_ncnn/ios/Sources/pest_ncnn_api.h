#pragma once

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32)
#define PEST_API __declspec(dllexport)
#else
#define PEST_API __attribute__((visibility("default")))
#endif

/** Each detection: x1,y1,x2,y2,score,class_id (6 floats). */
#define PEST_DET_STRIDE 6
#define PEST_MAX_DETS 64
#define PEST_NUM_CLASSES 5

/** Load ncnn param/bin. Returns 0 on success. */
PEST_API int pest_ncnn_init(const char* param_path, const char* bin_path);

PEST_API void pest_ncnn_release(void);

/**
 * Detect objects from RGBA8888 frame (letterbox 640).
 * out_dets: float[max_dets * 6], boxes in original image coords.
 * Returns number of detections (>=0) or negative on error.
 */
PEST_API int pest_ncnn_detect(const unsigned char* rgba, int width, int height,
                              float* out_dets, int max_dets, float conf_thresh);

/** Expected network input size (640). */
PEST_API int pest_ncnn_input_size(void);

#ifdef __cplusplus
}
#endif
