#import <Flutter/Flutter.h>

#ifdef __cplusplus
extern "C" {
#endif
void PestNcnnTouch(void);
int pest_ncnn_init(const char*, const char*);
void pest_ncnn_release(void);
int pest_ncnn_detect(const unsigned char*, int, int, float*, int, float);
int pest_ncnn_input_size(void);
#ifdef __cplusplus
}
#endif

@interface PestNcnnPlugin : NSObject <FlutterPlugin>
@end
