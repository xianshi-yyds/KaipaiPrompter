#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreImage/CoreImage.h>

NS_ASSUME_NONNULL_BEGIN

/// 桥接开源 pixpark/gpupixel (C++11 + OpenGL ES + 106点 MARSFace 人脸检测) 至 Swift 实时视频管线。
@interface GPUPixelBeautyBridge : NSObject

/// 当前 GPUPixel 管线是否已完成初始化且模型就绪
@property (nonatomic, assign, readonly) BOOL isEngineReady;

/// 更新实时美颜美型与美妆参数（均为 0.0 ... 1.0 归一化值）
- (void)updateSmooth:(float)smooth
              whiten:(float)whiten
             sharpen:(float)sharpen
            faceSlim:(float)faceSlim
          eyeEnlarge:(float)eyeEnlarge
            lipstick:(float)lipstick
             blusher:(float)blusher;

/// 对单帧 32BGRA 摄像头帧执行 GPUPixel 实时美颜、瘦脸、大眼、口红、腮红，输出正立 RGBA CIImage
- (nullable CIImage *)processPixelBuffer:(CVPixelBufferRef)pixelBuffer;

/// 主动清理 OpenGL ES 资源
- (void)reset;

@end

NS_ASSUME_NONNULL_END
