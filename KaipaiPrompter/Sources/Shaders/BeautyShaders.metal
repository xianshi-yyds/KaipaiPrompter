#include <metal_stdlib>
using namespace metal;

// MARK: - 纯净开拍 4.4.75 + MediaPipe 468点 3D 网格美颜参数结构（严格 16 字节对齐，256 bytes）

struct BeautyUniforms {
    // Row 0: 开拍 MTFilter_SkinBeautify 核心参数
    float skinSmoothing;      // 开拍 4x强光高反差去暗瑕磨皮 0..1
    float skinWhitening;      // 开拍官方 3D LUT 美白 0..1
    float skinColdWarm;       // 开拍官方 cold_lut/warm_lut 冷暖 -1..1
    float sharpen;            // 开拍 3x3 高反差立体清晰 0..1

    // Row 1: 开拍 Anatta 面部精修参数
    float removePouch;        // 开拍 RemovePouchAnatta 去黑眼圈/眼袋 0..1
    float removeNasolabial;   // 开拍暗纹提亮算法 去法令纹 0..1
    float brightEyes;         // 开拍 BrightEyeAnatta 亮眼提神 0..1
    float whiteTeeth;         // 开拍 WhiteTeethAnatta TeethWhiteLut 白牙 0..1

    // Row 2: 美型与人脸开关
    float faceSlimming;       // 瘦脸 0..1
    float eyeEnlarging;       // 大眼 0..1
    int   hasFace;            // 1 = 468点/Vision人脸有效, 0 = 无人脸
    float isEnabled;          // 1.0 = 启用美颜, 0.0 = 原图直通

    // Row 3: 画幅尺度与 LUT 类型
    float aspectRatio;        // width / height
    float faceWidth;          // 归一化人脸宽度
    float eyeRadius;          // 归一化单眼半径
    float whitenLutIs8x8;     // 1.0 = 512x512 (8x8), 0.0 = 64x64 (4x4)

    // Row 4: 资源与人像分割掩码状态标志
    float hasWhitenLut;       // 1.0 = 已加载美白 LUT
    float hasTempLut;         // 1.0 = 已加载 cold/warm LUT
    float hasTeethLut;        // 1.0 = 已加载 TeethWhiteLut.png
    float hasPersonMask;      // 1.0 = 已启用苹果原生像素级人像分割

    // Row 5: 双眼中心 (Metal Top-Left UV 0..1)
    float2 leftEyeCenter;
    float2 rightEyeCenter;

    // Row 6: 鼻尖中心 & 嘴唇中心
    float2 noseCenter;
    float2 mouthCenter;

    // Row 7: 嘴唇半径 & 左颊锚点
    float2 mouthRadius;
    float2 leftCheekAnchor;

    // Row 8: 左下颌角 & 右颊锚点
    float2 leftJawAnchor;
    float2 rightCheekAnchor;

    // Row 9: 右下颌角 & 左眼下泪沟内侧 (MediaPipe 233/453)
    float2 rightJawAnchor;
    float2 leftUnderEyeInner;

    // Row 10: 左眼下泪沟中点 (230/450) & 外侧 (111/340)
    float2 leftUnderEyeMid;
    float2 leftUnderEyeOuter;

    // Row 11: 右眼下泪沟内侧 & 中点
    float2 rightUnderEyeInner;
    float2 rightUnderEyeMid;

    // Row 12: 右眼下泪沟外侧 & 左法令纹起点 (203/423)
    float2 rightUnderEyeOuter;
    float2 leftFoldStart;

    // Row 13: 左法令纹中点 (206/426) & 终点 (212/432)
    float2 leftFoldMid;
    float2 leftFoldEnd;

    // Row 14: 右法令纹起点 & 中点
    float2 rightFoldStart;
    float2 rightFoldMid;

    // Row 15: 右法令纹终点 & 尾部对齐
    float2 rightFoldEnd;
    float2 padTail;
};

// MARK: - 通用几何、Catmull-Rom 重采样、3点弧线胶囊距离与开拍 3D LUT 采样

static inline float distAspect(float2 a, float2 b, float aspect) {
    float2 d = a - b;
    d.x *= aspect;
    return length(d);
}

static inline float distToSegmentAspect(float2 p, float2 a, float2 b, float aspect) {
    float2 pa = (p - a) * float2(aspect, 1.0f);
    float2 ba = (b - a) * float2(aspect, 1.0f);
    float denom = max(dot(ba, ba), 1e-6f);
    float h = clamp(dot(pa, ba) / denom, 0.0f, 1.0f);
    return length(pa - ba * h);
}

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

static inline float blendLinearLight(float base, float blend) {
    return clamp(base + 2.0f * blend - 1.0f, 0.0f, 1.0f);
}

static inline float blendHardLight(float base, float blend) {
    return (blend <= 0.5f)
        ? (2.0f * base * blend)
        : (1.0f - 2.0f * (1.0f - base) * (1.0f - blend));
}

/// 开拍 MTFilter_DetectionSkinMask.fs 原版 HSV 肤色检测 + 红蓝软门限 + 像素级人像分割保护
static inline float3 rgb2hsvKaipai(float3 c) {
    float4 K = float4(0.0f, -1.0f / 3.0f, 2.0f / 3.0f, -1.0f);
    float4 p = mix(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    return float3(abs(q.z + (q.w - q.y) / (6.0f * d + 1.0e-10f)), 0.0f, q.x);
}

static inline float computeKaipaiSkinMask(float3 rgb, float2 uv, float personProb, constant BeautyUniforms& u) {
    float3 hsv = rgb2hsvKaipai(rgb);
    float hue = hsv.x;
    float val = hsv.z;
    float opacity = 1.0f;

    if ((0.18f <= hue && hue <= 0.89f) || val <= 0.2f) {
        opacity = 0.0f;
    }
    if (0.16f < hue && hue < 0.18f) {
        opacity = min(opacity, (0.18f - hue) * 50.0f);
    }
    if (0.89f < hue && hue < 0.91f) {
        opacity = min(opacity, 1.0f - (0.91f - hue) * 50.0f);
    }
    if (0.2f < val && val < 0.3f) {
        opacity = min(opacity, 1.0f - (0.3f - val) * 10.0f);
    }

    float skinRed = 0.65f;
    float skinBlue = 0.72f;
    float offR = clamp(rgb.r - (skinRed - 0.5f), 0.0f, 1.0f);
    float alphaRB = (offR < 0.5f) ? (offR * 2.0f) : 1.0f;
    float offB = clamp(rgb.b - skinBlue, 0.0f, 1.0f);
    alphaRB = max(alphaRB - offB * 0.5f, 0.0f);
    float mask = clamp(opacity * alphaRB, 0.0f, 1.0f);

    // 苹果原生像素级人像分割：彻底屏蔽背景墙/家具误美颜
    if (u.hasPersonMask > 0.5f) {
        mask *= smoothstep(0.15f, 0.65f, personProb);
    }

    // 468点眼睛与嘴唇保护，防止磨皮糊掉睫毛和唇纹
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

/// 开拍 3dLut.fs 原版 Lut4x4 (64x64) 采样
static inline float3 kaipaiLut4x4Sample(
    float3 inColor,
    texture2d<float, access::sample> lutTex,
    sampler s
) {
    float blueColor = clamp(inColor.b, 0.0f, 1.0f) * 15.0f;
    float2 quad1;
    quad1.y = clamp(floor(floor(blueColor) * 0.25f), 0.0f, 3.0f);
    quad1.x = clamp(floor(blueColor) - (quad1.y * 4.0f), 0.0f, 3.0f);
    float2 quad2;
    quad2.y = clamp(floor(ceil(blueColor) * 0.25f), 0.0f, 3.0f);
    quad2.x = clamp(ceil(blueColor) - (quad2.y * 4.0f), 0.0f, 3.0f);

    float2 rg = clamp(inColor.rg, 0.0f, 1.0f);
    float2 texPos1 = quad1 * 0.25f + 0.0078125f + 0.234375f * rg;
    float2 texPos2 = quad2 * 0.25f + 0.0078125f + 0.234375f * rg;

    float3 c1 = lutTex.sample(s, texPos1).rgb;
    float3 c2 = lutTex.sample(s, texPos2).rgb;
    return mix(c1, c2, fract(blueColor));
}

/// 开拍 3dLut.fs 原版 Lut8x8 (512x512) 采样
static inline float3 kaipaiLut8x8Sample(
    float3 inColor,
    texture2d<float, access::sample> lutTex,
    sampler s
) {
    float blueColor = clamp(inColor.b, 0.0f, 1.0f) * 63.0f;
    float2 quad1;
    quad1.y = clamp(floor(floor(blueColor) * 0.125f), 0.0f, 7.0f);
    quad1.x = clamp(floor(blueColor) - (quad1.y * 8.0f), 0.0f, 7.0f);
    float2 quad2;
    quad2.y = clamp(floor(ceil(blueColor) * 0.125f), 0.0f, 7.0f);
    quad2.x = clamp(ceil(blueColor) - (quad2.y * 8.0f), 0.0f, 7.0f);

    float2 rg = clamp(inColor.rg, 0.0f, 1.0f);
    float2 texPos1 = quad1 * 0.125f + 0.0009765625f + 0.123046875f * rg;
    float2 texPos2 = quad2 * 0.125f + 0.0009765625f + 0.123046875f * rg;

    float3 c1 = lutTex.sample(s, texPos1).rgb;
    float3 c2 = lutTex.sample(s, texPos2).rgb;
    return mix(c1, c2, fract(blueColor));
}

// MARK: - Pass 1: 美型形变 + 开拍 HSV 肤色与人像分割 Mask

kernel void kpWarpAndSkinMaskKernel(
    texture2d<float, access::sample> inTexture     [[texture(0)]],
    texture2d<float, access::sample> personMaskTex [[texture(1)]],
    texture2d<float, access::write>  warpedTex     [[texture(2)]],
    constant BeautyUniforms&         u             [[buffer(0)]],
    uint2                            gid           [[thread_position_in_grid]]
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

    float personProb = (u.hasPersonMask > 0.5f) ? personMaskTex.sample(linSampler, uv).r : 1.0f;
    float skinMask = computeKaipaiSkinMask(rgb, uv, personProb, u);
    warpedTex.write(float4(rgb, skinMask), gid);
}

// MARK: - Pass 2 & 3: 开拍 MTFilter_Blur.fs 原版 9-tap 可分离模糊

kernel void kpBlurHKernel(
    texture2d<float, access::sample> warpedTex [[texture(0)]],
    texture2d<float, access::write>  blurHTex  [[texture(1)]],
    uint2                            gid       [[thread_position_in_grid]]
) {
    uint w = blurHTex.get_width();
    uint h = blurHTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texelStep = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texelStep;
    float radiusScale = max(1.0f, float(w) / 720.0f) * 1.8f;
    float2 off = float2(texelStep.x * radiusScale, 0.0f);

    float3 sum = warpedTex.sample(linSampler, uv).rgb;
    sum += warpedTex.sample(linSampler, uv + off * 1.0f).rgb;
    sum += warpedTex.sample(linSampler, uv - off * 1.0f).rgb;
    sum += warpedTex.sample(linSampler, uv + off * 2.0f).rgb;
    sum += warpedTex.sample(linSampler, uv - off * 2.0f).rgb;
    sum += warpedTex.sample(linSampler, uv + off * 3.0f).rgb;
    sum += warpedTex.sample(linSampler, uv - off * 3.0f).rgb;
    sum += warpedTex.sample(linSampler, uv + off * 4.0f).rgb;
    sum += warpedTex.sample(linSampler, uv - off * 4.0f).rgb;
    blurHTex.write(float4(sum * 0.1111111f, 1.0f), gid);
}

kernel void kpBlurVKernel(
    texture2d<float, access::sample> blurHTex [[texture(0)]],
    texture2d<float, access::write>  blurVTex [[texture(1)]],
    uint2                            gid      [[thread_position_in_grid]]
) {
    uint w = blurVTex.get_width();
    uint h = blurVTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texelStep = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texelStep;
    float radiusScale = max(1.0f, float(w) / 720.0f) * 1.8f;
    float2 off = float2(0.0f, texelStep.y * radiusScale);

    float3 sum = blurHTex.sample(linSampler, uv).rgb;
    sum += blurHTex.sample(linSampler, uv + off * 1.0f).rgb;
    sum += blurHTex.sample(linSampler, uv - off * 1.0f).rgb;
    sum += blurHTex.sample(linSampler, uv + off * 2.0f).rgb;
    sum += blurHTex.sample(linSampler, uv - off * 2.0f).rgb;
    sum += blurHTex.sample(linSampler, uv + off * 3.0f).rgb;
    sum += blurHTex.sample(linSampler, uv - off * 3.0f).rgb;
    sum += blurHTex.sample(linSampler, uv + off * 4.0f).rgb;
    sum += blurHTex.sample(linSampler, uv - off * 4.0f).rgb;
    blurVTex.write(float4(sum * 0.1111111f, 1.0f), gid);
}

// MARK: - Pass 4: 开拍 MTFilter_SkinBeautify.fs 原版磨皮 + 3x3 立体锐化 + 官方 3D LUT 美白/冷暖

kernel void kpSkinBeautifyKernel(
    texture2d<float, access::sample> warpedTex    [[texture(0)]],
    texture2d<float, access::sample> blurVTex     [[texture(1)]],
    texture2d<float, access::sample> whitenLutTex [[texture(2)]],
    texture2d<float, access::sample> coldLutTex   [[texture(3)]],
    texture2d<float, access::sample> warmLutTex   [[texture(4)]],
    texture2d<float, access::write>  skinOutTex   [[texture(5)]],
    constant BeautyUniforms&         u            [[buffer(0)]],
    uint2                            gid          [[thread_position_in_grid]]
) {
    uint w = skinOutTex.get_width();
    uint h = skinOutTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texelStep = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texelStep;

    float4 oriSample = warpedTex.sample(linSampler, uv);
    float3 oral = oriSample.rgb;
    float skinMask = oriSample.a;

    if (u.isEnabled < 0.5f) {
        skinOutTex.write(float4(oral, skinMask), gid);
        return;
    }

    float3 gauss = blurVTex.sample(linSampler, uv).rgb;
    float3 finalRGB = oral;

    if (u.skinSmoothing > 0.005f) {
        float3 curve = clamp(oral + 0.19f * oral * (1.0f - oral) * (1.0f - 0.35f * oral), 0.0f, 1.0f);
        float G = oral.g;
        float G1 = blendLinearLight(G, 1.0f - gauss.g);
        float G2 = mix(G, G1, 0.5f);
        G2 = blendHardLight(G2, G2);
        G2 = blendHardLight(G2, G2);
        G2 = blendHardLight(G2, G2);
        G2 = blendHardLight(G2, G2);
        float3 lifted = mix(curve, oral, G2);
        float3 evenSkin = mix(lifted, gauss, 0.28f * u.skinSmoothing * (1.0f - G2 * 0.45f));
        finalRGB = mix(oral, evenSkin, skinMask * u.skinSmoothing);
    }

    if (u.sharpen > 0.005f) {
        float sumG = 0.25f * oral.g;
        sumG += 0.125f  * warpedTex.sample(linSampler, uv + float2(-texelStep.x, 0.0f)).g;
        sumG += 0.125f  * warpedTex.sample(linSampler, uv + float2( texelStep.x, 0.0f)).g;
        sumG += 0.125f  * warpedTex.sample(linSampler, uv + float2(0.0f, -texelStep.y)).g;
        sumG += 0.125f  * warpedTex.sample(linSampler, uv + float2(0.0f,  texelStep.y)).g;
        sumG += 0.0625f * warpedTex.sample(linSampler, uv + float2( texelStep.x,  texelStep.y)).g;
        sumG += 0.0625f * warpedTex.sample(linSampler, uv + float2(-texelStep.x, -texelStep.y)).g;
        sumG += 0.0625f * warpedTex.sample(linSampler, uv + float2(-texelStep.x,  texelStep.y)).g;
        sumG += 0.0625f * warpedTex.sample(linSampler, uv + float2( texelStep.x, -texelStep.y)).g;

        float a = clamp(oral.g + 2.0f * (1.0f - sumG) - 1.0f, 0.0f, 1.0f);
        a = mix(a, oral.g, 0.5f);
        float flag = step(0.5f, a);
        float3 sharpCol = mix(2.0f * a * finalRGB, 1.0f - 2.0f * (1.0f - a) * (1.0f - finalRGB), flag);
        finalRGB = mix(finalRGB, sharpCol, u.sharpen * 0.65f);
    }

    if (u.skinWhitening > 0.005f && u.hasWhitenLut > 0.5f) {
        float3 whitenRGB = (u.whitenLutIs8x8 > 0.5f)
            ? kaipaiLut8x8Sample(finalRGB, whitenLutTex, linSampler)
            : kaipaiLut4x4Sample(finalRGB, whitenLutTex, linSampler);
        finalRGB = mix(finalRGB, whitenRGB, u.skinWhitening * (0.35f + 0.65f * skinMask));
    }

    if (abs(u.skinColdWarm) > 0.005f && u.hasTempLut > 0.5f) {
        float3 tempRGB = (u.skinColdWarm < 0.0f)
            ? kaipaiLut4x4Sample(finalRGB, coldLutTex, linSampler)
            : kaipaiLut4x4Sample(finalRGB, warmLutTex, linSampler);
        finalRGB = mix(finalRGB, tempRGB, abs(u.skinColdWarm) * (0.30f + 0.70f * skinMask));
    }

    skinOutTex.write(float4(clamp(finalRGB, 0.0f, 1.0f), skinMask), gid);
}

// MARK: - Pass 5: MediaPipe 468点 3D 弧线驱动的开拍 Anatta 精修（去黑眼圈 + 去法令纹 + 亮眼 + 白牙）

kernel void kpAnattaFinalKernel(
    texture2d<float, access::sample> skinOutTex  [[texture(0)]],
    texture2d<float, access::sample> teethLutTex [[texture(1)]],
    texture2d<float, access::write>  outTexture  [[texture(2)]],
    constant BeautyUniforms&         u           [[buffer(0)]],
    uint2                            gid         [[thread_position_in_grid]]
) {
    uint w = outTexture.get_width();
    uint h = outTexture.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texelStep = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texelStep;

    float4 skinSample = skinOutTex.sample(linSampler, uv);
    float3 color = skinSample.rgb;
    float skinMask = skinSample.a;

    if (u.isEnabled < 0.5f) {
        outTexture.write(float4(color, 1.0f), gid);
        return;
    }

    float aspect = u.aspectRatio;

    // 1. 开拍 RemovePouchAnatta 去黑眼圈/眼袋（MediaPipe 468点 3点真实泪沟弧线 + 向下采样苹果肌亮肤）
    if (u.removePouch > 0.005f && u.hasFace != 0) {
        float pouchRad = max(0.022f, u.eyeRadius * 0.85f);
        float dL = min(
            distToSegmentAspect(uv, u.leftUnderEyeInner, u.leftUnderEyeMid,   aspect),
            distToSegmentAspect(uv, u.leftUnderEyeMid,   u.leftUnderEyeOuter, aspect)
        );
        float dR = min(
            distToSegmentAspect(uv, u.rightUnderEyeInner, u.rightUnderEyeMid,   aspect),
            distToSegmentAspect(uv, u.rightUnderEyeMid,   u.rightUnderEyeOuter, aspect)
        );
        float eyeProtRad = max(0.015f, u.eyeRadius * 0.72f);
        float dEye = min(distAspect(uv, u.leftEyeCenter, aspect), distAspect(uv, u.rightEyeCenter, aspect));
        float eyeProt = smoothstep(eyeProtRad * 0.65f, eyeProtRad * 1.10f, dEye);
        float pouchMask = (1.0f - smoothstep(pouchRad * 0.16f, pouchRad * 1.15f, min(dL, dR))) * eyeProt * max(skinMask, 0.35f);

        if (pouchMask > 0.015f) {
            float2 step1 = float2(0.0018f, 0.0012f);
            float2 step2 = float2(0.0055f, 0.0075f);
            float3 sum1 = float3(0.0f);
            for (int t = -2; t <= 2; ++t) {
                for (int p = -2; p <= 2; ++p) {
                    sum1 += skinOutTex.sample(linSampler, uv + float2(float(t) * step1.x, float(p) * step1.y)).rgb;
                }
            }
            sum1 *= 0.04f;

            float3 sum2 = float3(0.0f);
            for (int t = -4; t <= 4; ++t) {
                for (int p = 0; p <= 4; ++p) {
                    sum2 += skinOutTex.sample(linSampler, uv + float2(float(t) * step2.x, float(p) * step2.y)).rgb;
                }
            }
            sum2 *= 0.0222222f;

            float3 imDiff = clamp((sum2 - sum1) * 1.85f + 0.045f * sum2, 0.0f, 0.34f);
            float3 softBase = mix(color, sum1, 0.32f * u.removePouch);
            float3 lifted = min(softBase + imDiff, float3(1.0f));
            color = mix(color, lifted, u.removePouch * pouchMask);
        }
    }

    // 2. 开拍暗纹提亮算法 去法令纹（MediaPipe 468点 203-206-212 / 423-426-432 真实法令纹弧线）
    if (u.removeNasolabial > 0.005f && u.hasFace != 0) {
        float foldRad = max(0.018f, u.faceWidth * 0.068f);
        float dLeft = min(
            distToSegmentAspect(uv, u.leftFoldStart, u.leftFoldMid, aspect),
            distToSegmentAspect(uv, u.leftFoldMid,   u.leftFoldEnd, aspect)
        );
        float dRight = min(
            distToSegmentAspect(uv, u.rightFoldStart, u.rightFoldMid, aspect),
            distToSegmentAspect(uv, u.rightFoldMid,   u.rightFoldEnd, aspect)
        );
        float dFold = min(dLeft, dRight);
        float foldMask = (1.0f - smoothstep(foldRad * 0.15f, foldRad * 1.15f, dFold)) * max(skinMask, 0.30f);

        if (foldMask > 0.015f) {
            float outwardSign = (dLeft <= dRight) ? -1.0f : 1.0f;
            float2 stepLocal = float2(0.0020f, 0.0014f);
            float3 localMean = float3(0.0f);
            for (int t = -2; t <= 2; ++t) {
                for (int p = -2; p <= 2; ++p) {
                    localMean += skinOutTex.sample(linSampler, uv + float2(float(t) * stepLocal.x, float(p) * stepLocal.y)).rgb;
                }
            }
            localMean *= 0.04f;

            float2 cheekOff = float2(outwardSign * max(0.022f, u.faceWidth * 0.085f), -0.006f);
            float3 cheekRef = float3(0.0f);
            cheekRef += skinOutTex.sample(linSampler, uv + cheekOff).rgb;
            cheekRef += skinOutTex.sample(linSampler, uv + cheekOff + float2(0.0f, -0.010f)).rgb;
            cheekRef += skinOutTex.sample(linSampler, uv + cheekOff + float2(0.0f,  0.010f)).rgb;
            cheekRef += skinOutTex.sample(linSampler, uv + cheekOff + float2(outwardSign * 0.008f, -0.005f)).rgb;
            cheekRef += skinOutTex.sample(linSampler, uv + cheekOff + float2(outwardSign * 0.008f,  0.005f)).rgb;
            cheekRef *= 0.2f;

            float3 foldDiff = clamp((cheekRef - localMean) * 1.75f + 0.035f * cheekRef, 0.0f, 0.30f);
            float3 smoothFold = mix(color, localMean, 0.38f * u.removeNasolabial);
            float3 lifted = min(smoothFold + foldDiff, float3(1.0f));
            color = mix(color, lifted, u.removeNasolabial * foldMask);
        }
    }

    // 3. 开拍 BrightEyeAnatta 亮眼
    if (u.brightEyes > 0.005f && u.hasFace != 0) {
        float eyeRad = max(0.018f, u.eyeRadius * 0.95f);
        float dEyeL = distAspect(uv, u.leftEyeCenter, aspect);
        float dEyeR = distAspect(uv, u.rightEyeCenter, aspect);
        float eyeMask = 1.0f - smoothstep(eyeRad * 0.35f, eyeRad * 1.05f, min(dEyeL, dEyeR));

        if (eyeMask > 0.02f) {
            float2 s1 = float2(0.00208f, 0.0f);
            float2 s2 = float2(0.0f, 0.00134f);
            float3 sumColor = float3(0.0f);
            for (int t = -2; t <= 2; ++t) {
                for (int p = -2; p <= 2; ++p) {
                    sumColor += skinOutTex.sample(linSampler, uv + float(t) * s1 + float(p) * s2).rgb;
                }
            }
            sumColor *= 0.04f;
            sumColor = clamp(sumColor + (color - sumColor) * 3.0f, 0.0f, 1.0f);
            sumColor = max(color, sumColor);
            color = mix(color, sumColor, u.brightEyes * eyeMask);
        }
    }

    // 4. 开拍 WhiteTeethAnatta 白牙（MediaPipe 内唇开口精准定位 + TeethWhiteLut.png）
    if (u.whiteTeeth > 0.005f && u.hasFace != 0 && u.hasTeethLut > 0.5f &&
        u.mouthRadius.x > 0.005f && u.mouthRadius.y > 0.005f) {
        float2 mRel = (uv - u.mouthCenter) / max(u.mouthRadius, float2(0.008f));
        float mouthMask = 1.0f - smoothstep(0.42f, 1.02f, length(mRel));
        if (mouthMask > 0.02f) {
            float cMax = max(color.r, max(color.g, color.b));
            float cMin = min(color.r, min(color.g, color.b));
            float sat = (cMax > 0.001f) ? ((cMax - cMin) / cMax) : 0.0f;
            float toothGate = smoothstep(0.38f, 0.72f, cMax) * (1.0f - smoothstep(0.18f, 0.38f, sat));
            if (toothGate > 0.02f) {
                float3 whiteCol = kaipaiLut4x4Sample(color, teethLutTex, linSampler);
                color = mix(color, whiteCol, u.whiteTeeth * mouthMask * toothGate);
            }
        }
    }

    outTexture.write(float4(clamp(color, 0.0f, 1.0f), 1.0f), gid);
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
