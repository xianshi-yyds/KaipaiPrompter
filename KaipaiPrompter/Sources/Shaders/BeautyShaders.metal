#include <metal_stdlib>
using namespace metal;

// MARK: - 纯净剪映原生美颜参数结构（严格 16 字节对齐，无任何旧美颜残留）

struct BeautyUniforms {
    // Row 0: 剪映 SmoothV12 + EffectFaceMakeup + Clarity 核心参数
    float skinSmoothing;      // 剪映 SmoothV12 高低频磨皮 0..1
    float blemishBrighten;    // 剪映 SmoothV12 暗斑/痘印 LUT 提亮 0..1
    float skinWhitening;      // 剪映 EffectFaceMakeup filter_skin LUT 美白 0..1
    float skinColdWarm;       // 剪映 EffectFaceMakeup temp_min/max LUT 冷暖 -1..1

    // Row 1: 剪映 Clarity + FaceWarpX 美型
    float clarity;            // 剪映 ClarityAndFoundation 防闪烁清晰度 0..1
    float faceSlimming;       // 剪映 FaceWarpX Catmull-Rom 瘦脸 0..1
    float eyeEnlarging;       // 剪映 FaceWarpX Catmull-Rom 大眼 0..1
    int   hasFace;            // 1=人脸追踪有效, 0=无人脸

    // Row 2: 画幅与尺度
    float aspectRatio;        // width / height
    float faceWidth;          // 归一化人脸宽度
    float eyeRadius;          // 归一化单眼半径
    float isEnabled;          // 1.0=启用美颜, 0.0=原图直通

    // Row 3: 双眼中心 (Metal Top-Left UV 0..1)
    float2 leftEyeCenter;
    float2 rightEyeCenter;

    // Row 4: 鼻尖中心 & 嘴唇中心
    float2 noseCenter;
    float2 mouthCenter;

    // Row 5: 左颊与左下颌角锚点
    float2 leftCheekAnchor;
    float2 leftJawAnchor;

    // Row 6: 右颊与右下颌角锚点
    float2 rightCheekAnchor;
    float2 rightJawAnchor;

    // Row 7: 嘴唇半径（仅用于 SmoothV12 磨皮保护嘴唇纹理）
    float2 mouthRadius;
    float2 padTail;
};

struct ClarityFrameUniforms {
    float frameIndex;     // 0.0 = 首帧, 1.0 = 后续帧启用 Ping-Pong IIR 防闪烁
    float hasBrightLut;   // 1.0 = 已加载 brighten.png
    float hasSkinLut;     // 1.0 = 已加载 filter_skin.png
    float hasTempLut;     // 1.0 = 已加载 temperature_min/max.png
};

// MARK: - 剪映核心几何、Catmull-Rom 重采样与 3D LUT 函数

static inline float distAspect(float2 a, float2 b, float aspect) {
    float2 d = a - b;
    d.x *= aspect;
    return length(d);
}

/// 剪映 FaceWarpX 原版 9-tap Catmull-Rom 双三次重采样
static inline float4 catmullRomResample(
    texture2d<float, access::sample> tex,
    sampler s,
    float2 uv,
    float2 texSize
) {
    if (texSize.x <= 1.0f || texSize.y <= 1.0f) {
        return tex.sample(s, uv);
    }
    float2 samplePos = uv * texSize;
    float2 texPos1 = floor(samplePos - 0.5f) + 0.5f;
    float2 f = samplePos - texPos1;
    float2 w0 = f * (-0.5f + f * (1.0f - 0.5f * f));
    float2 w1 = 1.0f + f * f * (-2.5f + 1.5f * f);
    float2 w2 = f * (0.5f + f * (2.0f - 1.5f * f));
    float2 w3 = f * f * (-0.5f + 0.5f * f);
    float2 w12 = w1 + w2;
    float2 offset12 = w2 / max(w12, float2(1e-5f));

    float2 texPos0  = (texPos1 - float2(1.0f)) / texSize;
    float2 texPos3  = (texPos1 + float2(2.0f)) / texSize;
    float2 texPos12 = (texPos1 + offset12) / texSize;

    float4 result = float4(0.0f);
    result += tex.sample(s, float2(texPos0.x,  texPos0.y))  * w0.x  * w0.y;
    result += tex.sample(s, float2(texPos12.x, texPos0.y))  * w12.x * w0.y;
    result += tex.sample(s, float2(texPos3.x,  texPos0.y))  * w3.x  * w0.y;
    result += tex.sample(s, float2(texPos0.x,  texPos12.y)) * w0.x  * w12.y;
    result += tex.sample(s, float2(texPos12.x, texPos12.y)) * w12.x * w12.y;
    result += tex.sample(s, float2(texPos3.x,  texPos12.y)) * w3.x  * w12.y;
    result += tex.sample(s, float2(texPos0.x,  texPos3.y))  * w0.x  * w3.y;
    result += tex.sample(s, float2(texPos12.x, texPos3.y))  * w12.x * w3.y;
    result += tex.sample(s, float2(texPos3.x,  texPos3.y))  * w3.x  * w3.y;
    return clamp(result, 0.0f, 1.0f);
}

static inline float2 warpEyeEnlarge(float2 uv, float2 center, float radius, float strength, float aspect) {
    if (strength <= 0.001f || radius <= 0.001f) { return uv; }
    float d = distAspect(uv, center, aspect);
    if (d >= radius) { return uv; }
    float norm = d / radius;
    float falloff = 1.0f - norm * norm;
    float scale = 1.0f - (strength * 0.28f) * (falloff * falloff);
    return center + (uv - center) * scale;
}

static inline float2 warpCheekSlim(float2 uv, float2 anchor, float2 target, float radius, float strength, float aspect) {
    if (strength <= 0.001f || radius <= 0.001f) { return uv; }
    float d = distAspect(uv, anchor, aspect);
    if (d >= radius) { return uv; }
    float norm = d / radius;
    float weight = 1.0f - norm * norm;
    weight = weight * weight;
    float2 pullDir = target - anchor;
    return uv - pullDir * (weight * strength * 0.16f);
}

static inline float3 rgb2hsvJianying(float3 c) {
    float4 K = float4(0.0f, -0.33333f, 0.66667f, -1.0f);
    float4 p = mix(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    return float3(abs(q.z + (q.w - q.y) / (6.0f * d + 1.0e-10f)), 0.0f, q.x);
}

/// 剪映 SmoothV12 肤色 Mask（已针对室内暖光放宽 HSV 容差，同时保护眼睛与嘴唇）
static inline float computeJianyingSkinMask(float3 rgb, float2 uv, constant BeautyUniforms& u) {
    float cb = -0.168736f * rgb.r - 0.331264f * rgb.g + 0.500000f * rgb.b + 0.5f;
    float cr =  0.500000f * rgb.r - 0.418688f * rgb.g - 0.081312f * rgb.b + 0.5f;
    float cbMask = smoothstep(0.26f, 0.35f, cb) * (1.0f - smoothstep(0.50f, 0.57f, cb));
    float crMask = smoothstep(0.49f, 0.535f, cr) * (1.0f - smoothstep(0.68f, 0.75f, cr));
    float luma = dot(rgb, float3(0.299f, 0.587f, 0.114f));
    float lumaMask = smoothstep(0.08f, 0.22f, luma);
    float skinProb = clamp(cbMask * crMask * lumaMask, 0.0f, 1.0f);

    float3 hsv = rgb2hsvJianying(rgb);
    float hsvOk = (hsv.x > 0.17f && hsv.x < 0.87f) ? 0.0f : 1.0f;
    float mask = skinProb * mix(0.65f, 1.0f, hsvOk);

    if (u.hasFace != 0) {
        float aspect = u.aspectRatio;
        float eProtRad = max(0.018f, u.eyeRadius * 0.90f);
        float dEyeL = distAspect(uv, u.leftEyeCenter, aspect);
        float dEyeR = distAspect(uv, u.rightEyeCenter, aspect);
        mask *= smoothstep(eProtRad * 0.55f, eProtRad * 1.15f, min(dEyeL, dEyeR));

        if (u.mouthRadius.x > 0.005f && u.mouthRadius.y > 0.005f) {
            float2 mRel = (uv - u.mouthCenter) / max(u.mouthRadius, float2(0.008f));
            mask *= smoothstep(0.55f, 1.10f, length(mRel));
        }
    }
    return clamp(mask, 0.0f, 1.0f);
}

/// 剪映原版 512x512 (8x8) 3D LUT 采样（brighten.png / filter_skin.png）
static inline float3 lut8x8Sample(
    float3 inColor,
    texture2d<float, access::sample> lutTex,
    sampler s
) {
    float blueColor = clamp(inColor.b, 0.0f, 1.0f) * 63.0f;
    float2 quad1;
    quad1.y = floor(floor(blueColor) / 8.0f);
    quad1.x = floor(blueColor) - (quad1.y * 8.0f);
    float2 quad2;
    quad2.y = floor(ceil(blueColor) / 8.0f);
    quad2.x = ceil(blueColor) - (quad2.y * 8.0f);

    float2 rg = clamp(inColor.rg, 0.0f, 1.0f);
    float2 texPos1 = quad1 * 0.125f + 0.5f / 512.0f + (0.125f - 1.0f / 512.0f) * rg;
    float2 texPos2 = quad2 * 0.125f + 0.5f / 512.0f + (0.125f - 1.0f / 512.0f) * rg;

    float3 c1 = lutTex.sample(s, texPos1).rgb;
    float3 c2 = lutTex.sample(s, texPos2).rgb;
    return mix(c1, c2, fract(blueColor));
}

/// 剪映原版 289x17 (17x17x17 水平条状) 3D LUT 采样（temperature_min.png / temperature_max.png）
static inline float3 lut17StripSample(
    float3 inColor,
    texture2d<float, access::sample> lutTex,
    sampler s
) {
    float b = clamp(inColor.b, 0.0f, 1.0f) * 16.0f;
    float b0 = floor(b);
    float b1 = min(16.0f, ceil(b));
    float r = clamp(inColor.r, 0.0f, 1.0f);
    float g = clamp(inColor.g, 0.0f, 1.0f);
    float u0 = (b0 * 17.0f + r * 16.0f + 0.5f) / 289.0f;
    float u1 = (b1 * 17.0f + r * 16.0f + 0.5f) / 289.0f;
    float v  = (g * 16.0f + 0.5f) / 17.0f;
    return mix(lutTex.sample(s, float2(u0, v)).rgb, lutTex.sample(s, float2(u1, v)).rgb, fract(b));
}

// MARK: - Pass 1: 剪映 FaceWarpX (Catmull-Rom) + SmoothV12 肤色 Mask

kernel void jyWarpAndSkinMaskKernel(
    texture2d<float, access::sample> inTexture   [[texture(0)]],
    texture2d<float, access::write>  warpedTex   [[texture(1)]],
    constant BeautyUniforms&         u           [[buffer(0)]],
    uint2                            gid         [[thread_position_in_grid]]
) {
    uint w = warpedTex.get_width();
    uint h = warpedTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texSize = float2(float(w), float(h));
    float2 uv = (float2(gid) + 0.5f) / texSize;

    float2 warpedUV = uv;
    bool didWarp = false;
    if (u.hasFace != 0 && u.isEnabled >= 0.5f) {
        float aspect = u.aspectRatio;
        if (u.eyeEnlarging > 0.005f) {
            float eRad = max(0.03f, u.eyeRadius * 1.65f);
            warpedUV = warpEyeEnlarge(warpedUV, u.leftEyeCenter, eRad, u.eyeEnlarging, aspect);
            warpedUV = warpEyeEnlarge(warpedUV, u.rightEyeCenter, eRad, u.eyeEnlarging, aspect);
            didWarp = true;
        }
        if (u.faceSlimming > 0.005f) {
            float cheekRad = max(0.08f, u.faceWidth * 0.44f);
            float jawRad   = max(0.07f, u.faceWidth * 0.38f);
            warpedUV = warpCheekSlim(warpedUV, u.leftCheekAnchor,  u.noseCenter, cheekRad, u.faceSlimming * 0.85f, aspect);
            warpedUV = warpCheekSlim(warpedUV, u.rightCheekAnchor, u.noseCenter, cheekRad, u.faceSlimming * 0.85f, aspect);
            warpedUV = warpCheekSlim(warpedUV, u.leftJawAnchor,    u.noseCenter, jawRad,   u.faceSlimming * 1.05f, aspect);
            warpedUV = warpCheekSlim(warpedUV, u.rightJawAnchor,   u.noseCenter, jawRad,   u.faceSlimming * 1.05f, aspect);
            didWarp = true;
        }
        warpedUV = clamp(warpedUV, float2(0.001f), float2(0.999f));
    }

    float3 rgb = didWarp
        ? catmullRomResample(inTexture, linSampler, warpedUV, texSize).rgb
        : inTexture.sample(linSampler, uv).rgb;

    float skinMask = computeJianyingSkinMask(rgb, uv, u);
    warpedTex.write(float4(rgb, skinMask), gid);
}

// MARK: - Pass 2 & 3: 剪映 SmoothV12 blur1/blur2 9-tap 可分离双边滤波 + 方差

static inline float4 jianyingBilateral9Tap(
    texture2d<float, access::sample> srcTex,
    sampler s,
    float2 uv,
    float2 stepOffset,
    bool outputVariance
) {
    float4 cur = srcTex.sample(s, uv);
    const float toleranceFactor = 5.2486386f;
    const float weights[4] = { 0.15f, 0.12f, 0.09f, 0.05f };

    float sumWeight = 0.18f;
    float3 sum = cur.rgb * 0.18f;
    float sumG = cur.g;

    for (int i = 0; i < 4; ++i) {
        float2 off = stepOffset * float(i + 1);
        float3 n1 = srcTex.sample(s, uv - off).rgb;
        float d1 = min(distance(cur.rgb, n1) * toleranceFactor, 1.0f);
        float w1 = weights[i] * (1.0f - d1);
        sumWeight += w1;
        sum += n1 * w1;
        sumG += n1.g;

        float3 n2 = srcTex.sample(s, uv + off).rgb;
        float d2 = min(distance(cur.rgb, n2) * toleranceFactor, 1.0f);
        float w2 = weights[i] * (1.0f - d2);
        sumWeight += w2;
        sum += n2 * w2;
        sumG += n2.g;
    }

    float avgG = sumG * 0.1111111f;
    float alphaOut = avgG;
    if (outputVariance) {
        float varColor = (cur.g - avgG) * 7.07f;
        alphaOut = min(varColor * varColor, 1.0f);
    }

    float3 outRGB;
    if (sumWeight < 0.4f) {
        outRGB = cur.rgb;
    } else if (sumWeight < 0.5f) {
        outRGB = mix(cur.rgb, sum / sumWeight, (sumWeight - 0.4f) / 0.1f);
    } else {
        outRGB = sum / sumWeight;
    }
    return float4(outRGB, alphaOut);
}

kernel void jyBilateralHKernel(
    texture2d<float, access::sample> warpedTex [[texture(0)]],
    texture2d<float, access::write>  blur1Tex  [[texture(1)]],
    uint2                            gid       [[thread_position_in_grid]]
) {
    uint w = blur1Tex.get_width();
    uint h = blur1Tex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texel = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texel;
    float resScale = max(1.0f, float(w) / 720.0f);

    float4 res = jianyingBilateral9Tap(warpedTex, linSampler, uv, float2(texel.x * 2.5f * resScale, 0.0f), false);
    blur1Tex.write(res, gid);
}

kernel void jyBilateralVKernel(
    texture2d<float, access::sample> blur1Tex [[texture(0)]],
    texture2d<float, access::write>  blur2Tex [[texture(1)]],
    uint2                            gid      [[thread_position_in_grid]]
) {
    uint w = blur2Tex.get_width();
    uint h = blur2Tex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texel = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texel;
    float resScale = max(1.0f, float(w) / 720.0f);

    float4 res = jianyingBilateral9Tap(blur1Tex, linSampler, uv, float2(0.0f, texel.y * 2.5f * resScale), true);
    blur2Tex.write(res, gid);
}

// MARK: - Pass 4: 剪映 SmoothV12 暗斑/痘印定向 brighten.png 3D LUT 提亮

kernel void jyBlemishBrightenKernel(
    texture2d<float, access::sample> warpedTex [[texture(0)]],
    texture2d<float, access::sample> blur2Tex  [[texture(1)]],
    texture2d<float, access::sample> lutTex    [[texture(2)]],
    texture2d<float, access::write>  blendTex  [[texture(3)]],
    constant BeautyUniforms&         u         [[buffer(0)]],
    constant ClarityFrameUniforms&   cf        [[buffer(1)]],
    uint2                            gid       [[thread_position_in_grid]]
) {
    uint w = blendTex.get_width();
    uint h = blendTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));

    float4 src = warpedTex.sample(linSampler, uv);
    float4 blur = blur2Tex.sample(linSampler, uv);
    float skinMask = src.a;
    float3 dstRGB = src.rgb;

    if (skinMask > 0.005f && u.blemishBrighten > 0.005f && cf.hasBrightLut > 0.5f) {
        const float darkThresholdFactor = 28.86751f;
        float cDistance = length(max(blur.rgb - src.rgb, float3(0.0f))) * darkThresholdFactor;
        if (cDistance > 0.5f && cDistance < 5.0f) {
            float3 brightRGB = lut8x8Sample(src.rgb, lutTex, linSampler);
            float mixWeight = clamp(skinMask * (0.0889f * cDistance + 0.355f) * u.blemishBrighten, 0.0f, 0.90f);
            dstRGB = mix(src.rgb, brightRGB, mixWeight);
        }
    }

    blendTex.write(float4(dstRGB, blur.a), gid);
}

// MARK: - Pass 5 & 6: 剪映 SmoothV12 blur3 (50.0) / blur4 (25.0) 36-tap 星形表面模糊 (2.0x 等效半径)

static inline float4 accumSurfaceSample(
    texture2d<float, access::sample> tex,
    sampler s,
    float4 sumVal,
    float centerGray,
    float2 coord,
    float valueFactor
) {
    float3 tmp = tex.sample(s, coord).rgb;
    float dg = tmp.g - centerGray;
    float w = 1.0f - min(dg * dg * valueFactor, 1.0f);
    sumVal.xyz += tmp * w;
    sumVal.w += w;
    return sumVal;
}

static inline float3 jianyingSurfaceBlur36Tap(
    texture2d<float, access::sample> tex,
    sampler s,
    float2 uv,
    float2 texel,
    float skinMask,
    float valueFactor
) {
    float3 centerColor = tex.sample(s, uv).rgb;
    if (skinMask <= 0.05f) {
        return centerColor;
    }

    const float scales[3] = { 0.6f, 1.2f, 4.0f };
    // 对齐剪映半分辨率 RT 的 2.0x 等效卷积半径，1080p 磨皮质感饱满且不丢毛孔
    float resScale = max(1.0f, (1.0f / max(texel.x, 1e-5f)) / 720.0f) * 2.0f;
    float2 unitUV = 0.45f * texel * resScale;
    float centerGray = centerColor.g;
    float4 sumVal = float4(centerColor, 1.0f);

    for (int i = 0; i < 3; ++i) {
        float2 su = scales[i] * unitUV;

        float2 s0 = su * float2(5.0f, 0.0f);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv + s0, valueFactor);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv - s0, valueFactor);

        float2 s1 = su * float2(0.0f, 5.0f);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv + s1, valueFactor);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv - s1, valueFactor);

        float2 s2 = su * float2(3.0f, 4.0f);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv + s2, valueFactor);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv - s2, valueFactor);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv + float2(-s2.x, s2.y), valueFactor);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv + float2(s2.x, -s2.y), valueFactor);

        float2 s3 = su * float2(4.0f, 3.0f);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv + s3, valueFactor);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv - s3, valueFactor);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv + float2(-s3.x, s3.y), valueFactor);
        sumVal = accumSurfaceSample(tex, s, sumVal, centerGray, uv + float2(s3.x, -s3.y), valueFactor);
    }

    return sumVal.xyz / max(sumVal.w, 1e-5f);
}

kernel void jySurfaceBlur3Kernel(
    texture2d<float, access::sample> blendTex  [[texture(0)]],
    texture2d<float, access::sample> warpedTex [[texture(1)]],
    texture2d<float, access::write>  blur3Tex  [[texture(2)]],
    uint2                            gid       [[thread_position_in_grid]]
) {
    uint w = blur3Tex.get_width();
    uint h = blur3Tex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texel = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texel;
    float skinMask = warpedTex.sample(linSampler, uv).a;

    float3 res = jianyingSurfaceBlur36Tap(blendTex, linSampler, uv, texel, skinMask, 50.0f);
    blur3Tex.write(float4(res, 1.0f), gid);
}

kernel void jySurfaceBlur4Kernel(
    texture2d<float, access::sample> blur3Tex  [[texture(0)]],
    texture2d<float, access::sample> warpedTex [[texture(1)]],
    texture2d<float, access::write>  blur4Tex  [[texture(2)]],
    uint2                            gid       [[thread_position_in_grid]]
) {
    uint w = blur4Tex.get_width();
    uint h = blur4Tex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texel = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texel;
    float skinMask = warpedTex.sample(linSampler, uv).a;

    float3 res = jianyingSurfaceBlur36Tap(blur3Tex, linSampler, uv, texel, skinMask, 25.0f);
    blur4Tex.write(float4(res, 1.0f), gid);
}

// MARK: - Pass 7: 剪映 ClarityAndFoundation prefusion 奇偶帧防闪烁时域梯度

kernel void jyClarityPrefusionKernel(
    texture2d<float, access::sample> warpedTex   [[texture(0)]],
    texture2d<float, access::sample> lastGradTex [[texture(1)]],
    texture2d<float, access::write>  currGradTex [[texture(2)]],
    constant ClarityFrameUniforms&   cf          [[buffer(0)]],
    uint2                            gid         [[thread_position_in_grid]]
) {
    uint w = currGradTex.get_width();
    uint h = currGradTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texelStep = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv4 = (float2(gid) + 0.5f) * texelStep;

    float2 uv0 = uv4 + texelStep * float2(-1.5f, -1.5f);
    float2 uv1 = uv4 + texelStep * float2( 0.0f, -1.5f);
    float2 uv2 = uv4 + texelStep * float2( 1.5f, -1.5f);
    float2 uv3 = uv4 + texelStep * float2(-1.5f,  0.0f);
    float2 uv5 = uv4 + texelStep * float2( 1.5f,  0.0f);
    float2 uv6 = uv4 + texelStep * float2(-1.5f,  1.5f);
    float2 uv7 = uv4 + texelStep * float2( 0.0f,  1.5f);
    float2 uv8 = uv4 + texelStep * float2( 1.5f,  1.5f);

    float a0 = warpedTex.sample(linSampler, uv0).g;
    float a1 = warpedTex.sample(linSampler, uv1).g;
    float a2 = warpedTex.sample(linSampler, uv2).g;
    float a3 = warpedTex.sample(linSampler, uv3).g;
    float a4 = warpedTex.sample(linSampler, uv4).g;
    float a5 = warpedTex.sample(linSampler, uv5).g;
    float a6 = warpedTex.sample(linSampler, uv6).g;
    float a7 = warpedTex.sample(linSampler, uv7).g;
    float a8 = warpedTex.sample(linSampler, uv8).g;

    float sum = a4 * 0.04f + (a0 + a2 + a6 + a8) * 0.16f + (a1 + a3 + a5 + a7) * 0.08f;
    float diff = a4 - sum;
    float gaoDiff = step(2.5f / 255.0f, abs(diff)) * 0.7f + 0.3f;

    float fuhao = sign(diff);
    const float decay = 0.333f * 255.0f;
    float grad = 2.5f * (log(1.0f + decay * abs(diff))) / decay * fuhao;
    float laoshiGrad = grad;

    if (cf.frameIndex > 0.98f) {
        float2 lastG = lastGradTex.sample(linSampler, uv4).rg;
        float realLast = (lastG.r - 0.5f) / 4.0f;
        grad = 0.05f * grad + 0.95f * realLast;

        float absImageDiff = 0.04f * abs(a4 - lastG.g);
        absImageDiff += 0.16f * abs(a0 - lastGradTex.sample(linSampler, uv0).g);
        absImageDiff += 0.08f * abs(a1 - lastGradTex.sample(linSampler, uv1).g);
        absImageDiff += 0.16f * abs(a2 - lastGradTex.sample(linSampler, uv2).g);
        absImageDiff += 0.08f * abs(a3 - lastGradTex.sample(linSampler, uv3).g);
        absImageDiff += 0.08f * abs(a5 - lastGradTex.sample(linSampler, uv5).g);
        absImageDiff += 0.16f * abs(a6 - lastGradTex.sample(linSampler, uv6).g);
        absImageDiff += 0.08f * abs(a7 - lastGradTex.sample(linSampler, uv7).g);
        absImageDiff += 0.16f * abs(a8 - lastGradTex.sample(linSampler, uv8).g);

        const float tolerate = 11.0f / 255.0f;
        float weight = min(absImageDiff / tolerate, 1.0f);
        grad = mix(grad, laoshiGrad, weight);
    }

    currGradTex.write(float4(clamp(grad * 4.0f + 0.5f, 0.0f, 1.0f), a4, gaoDiff, 1.0f), gid);
}

// MARK: - Pass 8: 纯剪映合成（SmoothV12 高低频 + filter_skin 美白 LUT + temp 冷暖 LUT + Clarity）

kernel void jyFinalComposeKernel(
    texture2d<float, access::sample> warpedTex   [[texture(0)]],
    texture2d<float, access::sample> blendTex    [[texture(1)]],
    texture2d<float, access::sample> blur3Tex    [[texture(2)]],
    texture2d<float, access::sample> blur4Tex    [[texture(3)]],
    texture2d<float, access::sample> currGradTex [[texture(4)]],
    texture2d<float, access::sample> skinLutTex  [[texture(5)]],
    texture2d<float, access::sample> tempMinTex  [[texture(6)]],
    texture2d<float, access::sample> tempMaxTex  [[texture(7)]],
    texture2d<float, access::write>  outTexture  [[texture(8)]],
    constant BeautyUniforms&         u           [[buffer(0)]],
    constant ClarityFrameUniforms&   cf          [[buffer(1)]],
    uint2                            gid         [[thread_position_in_grid]]
) {
    uint w = outTexture.get_width();
    uint h = outTexture.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texelStep = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texelStep;

    float4 oriSample = warpedTex.sample(linSampler, uv);
    float3 oriRGB = oriSample.rgb;
    float skinMask = oriSample.a;

    if (u.isEnabled < 0.5f) {
        outTexture.write(float4(oriRGB, 1.0f), gid);
        return;
    }

    float4 preSample = blendTex.sample(linSampler, uv);
    float3 blur3RGB  = blur3Tex.sample(linSampler, uv).rgb;
    float3 blur4RGB  = blur4Tex.sample(linSampler, uv).rgb;

    float3 color = oriRGB;

    // 1. 剪映 SmoothV12 高低频线性光 + 两段式磨皮
    if (u.skinSmoothing > 0.005f) {
        const float theta = 0.5f;
        float kMin = 1.0f - preSample.a / (preSample.a + theta);
        float smoothArea = skinMask * kMin;
        float smoothIntensity = clamp(u.skinSmoothing, 0.0f, 1.0f);

        float3 hColor = (preSample.rgb - blur3RGB) * 0.5f + 0.5f;
        float3 evenColor = clamp(blur4RGB + 2.0f * hColor - 1.0f, float3(0.0f), float3(1.0f));
        evenColor = mix(preSample.rgb, evenColor, smoothArea);

        float smoothFactor = mix(0.35f, smoothIntensity - 0.25f, step(0.6f, smoothIntensity));
        evenColor = mix(evenColor, blur4RGB, clamp(smoothFactor, 0.0f, 0.85f) * smoothArea);

        float finalIntensity = mix(smoothIntensity * 1.67f, 1.0f, step(0.6f, smoothIntensity));
        color = mix(oriRGB, evenColor, clamp(finalIntensity, 0.0f, 1.0f));
    }

    // 2. 剪映 EffectFaceMakeup 原版 filter_skin.png 512x512 肤色通透美白 LUT
    if (u.skinWhitening > 0.005f && cf.hasSkinLut > 0.5f) {
        float3 whitenRGB = lut8x8Sample(color, skinLutTex, linSampler);
        color = mix(color, whitenRGB, u.skinWhitening * (0.35f + 0.65f * skinMask));
    }

    // 3. 剪映 EffectFaceMakeup 原版 temperature_min/max.png 289x17 冷暖肤色 LUT
    if (abs(u.skinColdWarm) > 0.005f && cf.hasTempLut > 0.5f) {
        float3 tempRGB = (u.skinColdWarm < 0.0f)
            ? lut17StripSample(color, tempMinTex, linSampler)
            : lut17StripSample(color, tempMaxTex, linSampler);
        color = mix(color, tempRGB, abs(u.skinColdWarm) * (0.25f + 0.75f * skinMask));
    }

    // 4. 剪映 ClarityAndFoundation 防闪烁清晰度（面部皮肤降权 40%）
    if (u.clarity > 0.005f) {
        float3 centerVal = currGradTex.sample(linSampler, uv).rgb;
        float avgDiff = 0.04f * centerVal.b;
        avgDiff += 0.16f * currGradTex.sample(linSampler, uv + texelStep * float2(-1.5f, -1.5f)).b;
        avgDiff += 0.08f * currGradTex.sample(linSampler, uv + texelStep * float2( 0.0f, -1.5f)).b;
        avgDiff += 0.16f * currGradTex.sample(linSampler, uv + texelStep * float2( 1.5f, -1.5f)).b;
        avgDiff += 0.08f * currGradTex.sample(linSampler, uv + texelStep * float2(-1.5f,  0.0f)).b;
        avgDiff += 0.08f * currGradTex.sample(linSampler, uv + texelStep * float2( 1.5f,  0.0f)).b;
        avgDiff += 0.16f * currGradTex.sample(linSampler, uv + texelStep * float2(-1.5f,  1.5f)).b;
        avgDiff += 0.08f * currGradTex.sample(linSampler, uv + texelStep * float2( 0.0f,  1.5f)).b;
        avgDiff += 0.16f * currGradTex.sample(linSampler, uv + texelStep * float2( 1.5f,  1.5f)).b;

        float maskRatio = 1.0f - 0.4f * skinMask;
        float lastGrad = (centerVal.r - 0.5f) / 4.0f;
        float3 sharpColor = clamp(color + float3(avgDiff * 1.35f * lastGrad), 0.0f, 1.0f);
        color = mix(color, sharpColor, u.clarity * maskRatio);
    }

    outTexture.write(float4(color, 1.0f), gid);
}

// MARK: - 0.1ms 全屏 Aspect-Fill 零拷贝预览渲染着色器

struct PreviewVertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct PreviewScaleUniforms {
    float2 uvScale;
    float2 uvOffset;
};

vertex PreviewVertexOut previewVertexShader(
    uint vertexID [[vertex_id]],
    constant PreviewScaleUniforms& p [[buffer(0)]]
) {
    const float2 positions[4] = {
        float2(-1.0f,  1.0f),
        float2( 1.0f,  1.0f),
        float2(-1.0f, -1.0f),
        float2( 1.0f, -1.0f)
    };
    const float2 baseUVs[4] = {
        float2(0.0f, 0.0f),
        float2(1.0f, 0.0f),
        float2(0.0f, 1.0f),
        float2(1.0f, 1.0f)
    };

    PreviewVertexOut out;
    out.position = float4(positions[vertexID], 0.0f, 1.0f);
    out.texCoord = baseUVs[vertexID] * p.uvScale + p.uvOffset;
    return out;
}

fragment float4 previewFragmentShader(
    PreviewVertexOut in [[stage_in]],
    texture2d<float, access::sample> tex [[texture(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    return tex.sample(s, in.texCoord);
}
