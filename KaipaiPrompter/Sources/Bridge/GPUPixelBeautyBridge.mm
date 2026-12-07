#import "GPUPixelBeautyBridge.h"
#import <UIKit/UIKit.h>

#include <cmath>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#import <gpupixel/gpupixel.h>

using namespace gpupixel;

@interface GPUPixelBeautyBridge () {
  std::mutex _engineMutex;
  std::shared_ptr<SourceRawData> _sourceRawData;
  std::shared_ptr<LipstickFilter> _lipstickFilter;
  std::shared_ptr<BlusherFilter> _blusherFilter;
  std::shared_ptr<FaceReshapeFilter> _faceReshapeFilter;
  std::shared_ptr<BeautyFaceFilter> _beautyFaceFilter;
  std::shared_ptr<SinkRawData> _sinkRawData;
  std::shared_ptr<FaceDetector> _faceDetector;

  BOOL _initialized;
  BOOL _initFailed;
  BOOL _appIsActive;

  float _smooth;
  float _whiten;
  float _sharpen;
  float _faceSlim;
  float _eyeEnlarge;
  float _lipstick;
  float _blusher;
  BOOL _paramsDirty;

  CGColorSpaceRef _srgbColorSpace;
}
@end

@implementation GPUPixelBeautyBridge

- (instancetype)init {
  self = [super init];
  if (self) {
    _initialized = NO;
    _initFailed = NO;
    _paramsDirty = YES;
    _srgbColorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!_srgbColorSpace) {
      _srgbColorSpace = CGColorSpaceCreateDeviceRGB();
    }

    if ([NSThread isMainThread]) {
      _appIsActive = ([UIApplication sharedApplication].applicationState == UIApplicationStateActive);
    } else {
      _appIsActive = YES;
      dispatch_async(dispatch_get_main_queue(), ^{
        std::lock_guard<std::mutex> lock(self->_engineMutex);
        self->_appIsActive = ([UIApplication sharedApplication].applicationState == UIApplicationStateActive);
      });
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleDidBecomeActive)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleWillResignActive)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
  }
  return self;
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [self reset];
  if (_srgbColorSpace) {
    CGColorSpaceRelease(_srgbColorSpace);
    _srgbColorSpace = NULL;
  }
}

- (void)handleDidBecomeActive {
  std::lock_guard<std::mutex> lock(_engineMutex);
  _appIsActive = YES;
}

- (void)handleWillResignActive {
  std::lock_guard<std::mutex> lock(_engineMutex);
  _appIsActive = NO;
}

- (BOOL)isEngineReady {
  std::lock_guard<std::mutex> lock(_engineMutex);
  return _initialized && !_initFailed;
}

- (void)updateSmooth:(float)smooth
              whiten:(float)whiten
             sharpen:(float)sharpen
            faceSlim:(float)faceSlim
          eyeEnlarge:(float)eyeEnlarge
            lipstick:(float)lipstick
             blusher:(float)blusher {
  std::lock_guard<std::mutex> lock(_engineMutex);
  _smooth = fmaxf(0.0f, fminf(1.0f, smooth));
  _whiten = fmaxf(0.0f, fminf(1.0f, whiten));
  _sharpen = fmaxf(0.0f, fminf(1.0f, sharpen));
  _faceSlim = fmaxf(0.0f, fminf(1.0f, faceSlim));
  _eyeEnlarge = fmaxf(0.0f, fminf(1.0f, eyeEnlarge));
  _lipstick = fmaxf(0.0f, fminf(1.0f, lipstick));
  _blusher = fmaxf(0.0f, fminf(1.0f, blusher));
  _paramsDirty = YES;
}

- (NSString *)resolveGPUPixelResourceRoot {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSMutableArray<NSString *> *candidates = [NSMutableArray array];

  NSString *privateFrameworks = [[NSBundle mainBundle] privateFrameworksPath];
  if (privateFrameworks.length > 0) {
    [candidates addObject:[privateFrameworks stringByAppendingPathComponent:@"gpupixel.framework"]];
  }
  NSString *mainRes = [[NSBundle mainBundle] resourcePath];
  if (mainRes.length > 0) {
    [candidates addObject:[mainRes stringByAppendingPathComponent:@"GPUPixelResources"]];
    [candidates addObject:mainRes];
  }

  for (NSString *dir in candidates) {
    NSString *detModel = [dir stringByAppendingPathComponent:@"models/face_det.mars_model"];
    NSString *alignModel = [dir stringByAppendingPathComponent:@"models/face_align.mars_model"];
    NSString *blusherPng = [dir stringByAppendingPathComponent:@"res/blusher.png"];
    if ([fm fileExistsAtPath:detModel] &&
        [fm fileExistsAtPath:alignModel] &&
        [fm fileExistsAtPath:blusherPng]) {
      return dir;
    }
  }
  return nil;
}

- (BOOL)ensureInitializedLocked {
  if (_initialized) {
    return YES;
  }
  if (_initFailed || !_appIsActive) {
    return NO;
  }

  NSString *resourceRoot = [self resolveGPUPixelResourceRoot];
  if (resourceRoot.length == 0) {
    _initFailed = YES;
    return NO;
  }

  GPUPixel::SetResourcePath([resourceRoot UTF8String]);

  _sourceRawData = SourceRawData::Create();
  _lipstickFilter = LipstickFilter::Create();
  _blusherFilter = BlusherFilter::Create();
  _faceReshapeFilter = FaceReshapeFilter::Create();
  _beautyFaceFilter = BeautyFaceFilter::Create();
  _sinkRawData = SinkRawData::Create();
  _faceDetector = FaceDetector::Create();

  if (!_sourceRawData || !_lipstickFilter || !_blusherFilter ||
      !_faceReshapeFilter || !_beautyFaceFilter || !_sinkRawData || !_faceDetector) {
    [self destroyPipelineLocked];
    _initFailed = YES;
    return NO;
  }

  _sourceRawData->AddSink(_lipstickFilter)
      ->AddSink(_blusherFilter)
      ->AddSink(_faceReshapeFilter)
      ->AddSink(_beautyFaceFilter)
      ->AddSink(_sinkRawData);

  _initialized = YES;
  _paramsDirty = YES;
  [self applyParametersLocked];
  return YES;
}

- (void)applyParametersLocked {
  if (!_initialized || !_paramsDirty) {
    return;
  }
  // 映射到 GPUPixel 经过校准的商业自然区间（与官方 iOS Demo 一致并针对中文口播优化）
  _beautyFaceFilter->SetBlurAlpha(_smooth * 0.92f);
  _beautyFaceFilter->SetWhite(_whiten * 0.46f);
  _beautyFaceFilter->SetSharpen(_sharpen * 1.15f);
  _faceReshapeFilter->SetFaceSlimLevel(_faceSlim * 0.11f);
  _faceReshapeFilter->SetEyeZoomLevel(_eyeEnlarge * 0.14f);
  _lipstickFilter->SetBlendLevel(_lipstick * 0.65f);
  _blusherFilter->SetBlendLevel(_blusher * 0.65f);
  _paramsDirty = NO;
}

- (nullable CIImage *)processPixelBuffer:(CVPixelBufferRef)pixelBuffer {
  if (!pixelBuffer) {
    return nil;
  }

  std::lock_guard<std::mutex> lock(_engineMutex);
  if (!_appIsActive) {
    return nil;
  }
  if (![self ensureInitializedLocked]) {
    return nil;
  }

  [self applyParametersLocked];

  CVReturn lockResult = CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
  if (lockResult != kCVReturnSuccess) {
    return nil;
  }

  size_t width = CVPixelBufferGetWidth(pixelBuffer);
  size_t height = CVPixelBufferGetHeight(pixelBuffer);
  size_t stride = CVPixelBufferGetBytesPerRow(pixelBuffer);
  const uint8_t *pixels = (const uint8_t *)CVPixelBufferGetBaseAddress(pixelBuffer);

  if (!pixels || width == 0 || height == 0 || stride < width * 4) {
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    return nil;
  }

  // 与 GPUPixel 内部 GL 纹理宽度 (stride / 4) 对齐，避免 iOS 64 字节行对齐带来的关键点偏移
  int texWidth = (int)(stride / 4);
  int imgHeight = (int)height;
  int imgStride = (int)stride;

  BOOL needsFaceLandmarks = (_faceSlim > 0.005f || _eyeEnlarge > 0.005f ||
                             _lipstick > 0.005f || _blusher > 0.005f);
  if (needsFaceLandmarks) {
    std::vector<float> landmarks = _faceDetector->Detect(
        pixels, texWidth, imgHeight, imgStride,
        GPUPIXEL_MODE_FMT_VIDEO, GPUPIXEL_FRAME_TYPE_BGRA);
    _lipstickFilter->SetFaceLandmarks(landmarks);
    _blusherFilter->SetFaceLandmarks(landmarks);
    _faceReshapeFilter->SetFaceLandmarks(landmarks);
  } else {
    static const std::vector<float> kEmptyLandmarks;
    _lipstickFilter->SetFaceLandmarks(kEmptyLandmarks);
    _blusherFilter->SetFaceLandmarks(kEmptyLandmarks);
    _faceReshapeFilter->SetFaceLandmarks(kEmptyLandmarks);
  }

  _sourceRawData->ProcessData(pixels, (int)width, imgHeight, imgStride, GPUPIXEL_FRAME_TYPE_BGRA);
  CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);

  const uint8_t *rgba = _sinkRawData->GetRgbaBuffer();
  int outW = _sinkRawData->GetWidth();
  int outH = _sinkRawData->GetHeight();

  if (!rgba || outW <= 0 || outH <= 0) {
    return nil;
  }

  size_t byteCount = (size_t)outW * (size_t)outH * 4;
  NSData *bitmapData = [NSData dataWithBytes:rgba length:byteCount];
  if (!bitmapData) {
    return nil;
  }

  CIImage *ciImage = [CIImage imageWithBitmapData:bitmapData
                                      bytesPerRow:(size_t)outW * 4
                                             size:CGSizeMake(outW, outH)
                                           format:kCIFormatRGBA8
                                       colorSpace:_srgbColorSpace];
  if (!ciImage) {
    return nil;
  }

  // 若行对齐导致 outW > width，精确裁去右侧多余的字节填充列
  if (outW > (int)width || outH > (int)height) {
    ciImage = [ciImage imageByCroppingToRect:CGRectMake(0, 0, (CGFloat)width, (CGFloat)height)];
  }
  return ciImage;
}

- (void)destroyPipelineLocked {
  _beautyFaceFilter.reset();
  _faceReshapeFilter.reset();
  _lipstickFilter.reset();
  _blusherFilter.reset();
  _sinkRawData.reset();
  _sourceRawData.reset();
  _faceDetector.reset();
  _initialized = NO;
}

- (void)reset {
  std::lock_guard<std::mutex> lock(_engineMutex);
  [self destroyPipelineLocked];
}

@end
