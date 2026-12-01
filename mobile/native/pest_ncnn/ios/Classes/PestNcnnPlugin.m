#import "PestNcnnPlugin.h"
#import <stdint.h>
#import <stdlib.h>

void PestNcnnTouch(void) {
  volatile intptr_t keep = 0;
  keep ^= (intptr_t)(void*)&pest_ncnn_init;
  keep ^= (intptr_t)(void*)&pest_ncnn_release;
  keep ^= (intptr_t)(void*)&pest_ncnn_detect;
  keep ^= (intptr_t)(void*)&pest_ncnn_input_size;
  if (keep == 0x7fffffff) {
    abort();
  }
}

@implementation PestNcnnPlugin
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
  PestNcnnTouch();
}
@end
