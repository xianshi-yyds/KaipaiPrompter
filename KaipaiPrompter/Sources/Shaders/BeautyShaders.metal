#include <metal_stdlib>
using namespace metal;

// MARK: - Swift <-> Metal 共享参数结构（严格 8/16 字节对齐，禁止使用 float3）

struct BeautyUniforms {
    // Row 0: 基础美颜强度
    float skinSmoothing;      // 磨皮柔肤 0..1 (Jianying SmoothV12)
    float skinWhitening;      // 肤色美白 0..1
    float rosyComplexion;     // 红润气色 0..1
    float clarity;            // 五官清晰 0..1 (Jianying ClarityAndFoundation)

    // Row 1: 五官美型与局部去纹
    float faceSlimming;       // AI 瘦脸 0..1 (Jianying FaceWarpX Catmull-Rom)
    float eyeEnlarging;       // AI 大眼 0..1
    float nasolabialRemoval;  // AI 去法令纹 0..1
    float darkCircleRemoval;  // AI 淡黑眼圈 0..1

    // Row 2: 美妆与模式
    float lipstick;           // 自然口红 0..1
    float blusher;            // 元气腮红 0..1
    int   filterPreset;       // 0=原图, 1=清透, 2=冷白皮, 3=奶油肌, 4=蜜桃, 5=高级感
    int   hasFace;            // 1=人脸追踪有效, 0=无人脸

    // Row 3: 画幅与人脸尺度
    float aspectRatio;        // width / height
    float faceWidth;          // 归一化人脸宽度
    float eyeRadius;          // 归一化单眼半径
    float isEnabled;          // 1.0=启用美颜, 0.0=原图直通

    // Row 4: 双眼中心 (Metal Top-Left UV 0..1)
    float2 leftEyeCenter;
    float2 rightEyeCenter;

    // Row 5: 鼻尖中心 & 嘴唇中心
    float2 noseCenter;
    float2 mouthCenter;

    // Row 6: 左颊与左下颌角瘦脸锚点
    float2 leftCheekAnchor;
    float2 leftJawAnchor;

    // Row 7: 右颊与右下颌角瘦脸锚点
    float2 rightCheekAnchor;
    float2 rightJawAnchor;

    // Row 8: 左侧法令纹弧线 + 嘴唇半径
    float2 leftFoldStart;
    float2 leftFoldMid;
    float2 leftFoldEnd;
    float2 mouthRadius;

    // Row 9: 右侧法令纹弧线 + 左侧腮红中心
    float2 rightFoldStart;
    float2 rightFoldMid;
    float2 rightFoldEnd;
    float2 leftBlushCenter;

    // Row 10: 右侧腮红 + 眼下黑眼圈弧线 + 下巴点
    float2 rightBlushCenter;
    float2 leftUnderEyeInner;
    float2 leftUnderEyeOuter;
    float2 rightUnderEyeInner;
    float2 rightUnderEyeOuter;
    float2 chinPoint;
};

struct ClarityFrameUniforms {
    float frameIndex;   // 0.0 = 首帧, 1.0 = 后续帧启用 Ping-Pong IIR 防闪烁
    float hasLut;       // 1.0 = 已加载剪映 brighten.png 512x512 LUT
    float pad0;
    float pad1;
};

// MARK: - 剪映核心几何、插值与色彩辅助函数

static inline float distAspect(float2 a, float2 b, float aspect) {
    float2 d = a - b;
    d.x *= aspect;
    return length(d);
}

static inline float sdSegmentAspect(float2 p, float2 a, float2 b, float aspect) {
    float2 pa = p - a;
    float2 ba = b - a;
    pa.x *= aspect;
    ba.x *= aspect;
    float denom = max(dot(ba, ba), 1e-6f);
    float h = clamp(dot(pa, ba) / denom, 0.0f, 1.0f);
    return length(pa - ba * h);
}

/// 剪映 FaceWarpX 原版 9-tap Catmull-Rom 双三次重采样（解决瘦脸/大眼边缘发糊）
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

/// 剪映 SmoothV12 原版 rgb2hsv 肤色空间剔除（ef1c.frag）
static inline float3 rgb2hsvJianying(float3 c) {
    float4 K = float4(0.0f, -0.33333f, 0.66667f, -1.0f);
    float4 p = mix(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    float e = 1.0e-10f;
    return float3(abs(q.z + (q.w - q.y) / (6.0f * d + e)), 0.0f, q.x);
}

/// 融合剪映 SmoothV12 HSV 剔除 + YCbCr 肤色概率 + 五官（眼/唇）保护遮罩
static inline float computeJianyingSkinMask(float3 rgb, float2 uv, constant BeautyUniforms& u) {
    // 1. 剪映 SmoothV12 HSV 门控
    float3 hsv = rgb2hsvJianying(rgb);
    float hsvOpacity = 1.0f;
    if ((0.10f <= hsv.x && hsv.x <= 0.89f) || hsv.z <= 0.30f) {
        hsvOpacity = 0.0f;
    }
    if (0.30f < hsv.z && hsv.z < 0.32f) {
        hsvOpacity = min(hsvOpacity, (hsv.z - 0.30f) * 50.0f);
    }

    // 2. YCbCr 软羽化肤色概率（替代端侧 skin_seg，精准护发/护背景）
    float cb = -0.168736f * rgb.r - 0.331264f * rgb.g + 0.500000f * rgb.b + 0.5f;
    float cr =  0.500000f * rgb.r - 0.418688f * rgb.g - 0.081312f * rgb.b + 0.5f;
    float cbMask = smoothstep(0.28f, 0.36f, cb) * (1.0f - smoothstep(0.49f, 0.56f, cb));
    float crMask = smoothstep(0.50f, 0.54f, cr) * (1.0f - smoothstep(0.67f, 0.74f, cr));
    float luma = dot(rgb, float3(0.299f, 0.587f, 0.114f));
    float lumaMask = smoothstep(0.10f, 0.24f, luma);
    float skinProb = clamp(cbMask * crMask * lumaMask, 0.0f, 1.0f);

    float mask = min(skinProb, max(hsvOpacity, skinProb * 0.55f));

    // 3. 五官保护（眼睛、嘴唇自动避让磨皮，等效剪映 faceMask.png B 通道）
    if (u.hasFace != 0) {
        float aspect = u.aspectRatio;
        float eProtRad = max(0.018f, u.eyeRadius * 0.92f);
        float dEyeL = distAspect(uv, u.leftEyeCenter, aspect);
        float dEyeR = distAspect(uv, u.rightEyeCenter, aspect);
        float eyeProtect = smoothstep(eProtRad * 0.55f, eProtRad * 1.15f, min(dEyeL, dEyeR));
        mask *= eyeProtect;

        if (u.mouthRadius.x > 0.005f && u.mouthRadius.y > 0.005f) {
            float2 mRel = (uv - u.mouthCenter) / max(u.mouthRadius, float2(0.008f));
            float lipProtect = smoothstep(0.55f, 1.10f, length(mRel));
            mask *= lipProtect;
        }
    }
    return clamp(mask, 0.0f, 1.0f);
}

/// 剪映 SmoothV12 原版 512x512 8x8 3D LUT 采样（2262.frag）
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

static inline float3 applyWhiteningCurve(float3 rgb, float amount) {
    if (amount <= 0.001f) { return rgb; }
    float beta = 1.0f + amount * 2.6f;
    float3 lifted = log(rgb * (beta - 1.0f) + 1.0f) / log(beta);
    return mix(rgb, lifted, amount * 0.72f);
}

static inline float3 applySaturationVibrance(float3 rgb, float satDelta, float vibAmount) {
    float luma = dot(rgb, float3(0.299f, 0.587f, 0.114f));
    float maxC = max(rgb.r, max(rgb.g, rgb.b));
    float minC = min(rgb.r, min(rgb.g, rgb.b));
    float curSat = maxC - minC;
    float adaptive = 1.0f + satDelta + vibAmount * (1.0f - curSat);
    return clamp(mix(float3(luma), rgb, adaptive), 0.0f, 1.0f);
}

static inline float3 applyColorFilterPreset(float3 rgb, int preset) {
    if (preset == 0) {
        return rgb;
    } else if (preset == 1) {
        float3 c = (rgb - 0.5f) * 1.035f + 0.508f;
        return applySaturationVibrance(clamp(c, 0.0f, 1.0f), 0.03f, 0.06f);
    } else if (preset == 2) {
        float3 lifted = applyWhiteningCurve(rgb, 0.36f);
        lifted.r *= 0.995f;
        lifted.g *= 0.998f;
        lifted.b = min(1.0f, lifted.b * 1.045f + 0.012f);
        return clamp(lifted, 0.0f, 1.0f);
    } else if (preset == 3) {
        float3 c = rgb * 0.95f + 0.032f;
        c.r = min(1.0f, c.r * 1.028f);
        c.g = min(1.0f, c.g * 1.012f);
        c.b *= 0.975f;
        return clamp(c, 0.0f, 1.0f);
    } else if (preset == 4) {
        float3 c = applyWhiteningCurve(rgb, 0.20f);
        c.r = min(1.0f, c.r * 1.045f + 0.008f);
        c.g = min(1.0f, c.g * 0.992f);
        c.b = min(1.0f, c.b * 1.015f);
        return applySaturationVibrance(clamp(c, 0.0f, 1.0f), 0.02f, 0.14f);
    } else if (preset == 5) {
        float3 s = rgb * rgb * (3.0f - 2.0f * rgb);
        float3 c = mix(rgb, s, 0.18f);
        c.b = min(1.0f, c.b * 1.02f);
        return applySaturationVibrance(clamp(c, 0.0f, 1.0f), -0.05f, 0.04f);
    }
    return rgb;
}

// MARK: - Pass 1: 剪映 FaceWarpX (Catmull-Rom) 形变 + SmoothV12 肤色 Mask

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

// MARK: - Pass 2 & 3: 剪映 SmoothV12 blur1/blur2 可分离 9-tap 双边滤波 + 方差提取

static inline float4 jianyingBilateral9Tap(
    texture2d<float, access::sample> srcTex,
    sampler s,
    float2 uv,
    float2 stepOffset,
    bool outputVariance
) {
    float4 cur = srcTex.sample(s, uv);
    float skinArea = cur.a;
    if (skinArea <= 0.05f && !outputVariance) {
        return float4(cur.rgb, cur.g);
    }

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

// MARK: - Pass 4: 剪映 SmoothV12 blend 暗斑/痘印定向 LUT 提亮（2262.frag）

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

    if (skinMask > 0.005f && u.skinSmoothing > 0.005f) {
        const float darkThresholdFactor = 28.86751f;
        float cDistance = length(max(blur.rgb - src.rgb, float3(0.0f))) * darkThresholdFactor;
        if (cDistance > 0.5f && cDistance < 5.0f) {
            float3 brightRGB = (cf.hasLut > 0.5f)
                ? lut8x8Sample(src.rgb, lutTex, linSampler)
                : applyWhiteningCurve(src.rgb, 0.45f);
            float mixWeight = clamp(skinMask * (0.0889f * cDistance + 0.355f) * min(1.0f, u.skinSmoothing * 1.4f), 0.0f, 0.85f);
            dstRGB = mix(src.rgb, brightRGB, mixWeight);
        }
    }

    // 透传 blur2.a (局部方差 varColor) 供最终高低频边缘保护使用
    blendTex.write(float4(dstRGB, blur.a), gid);
}

// MARK: - Pass 5 & 6: 剪映 SmoothV12 blur3 (valueFactor=50) / blur4 (valueFactor=25) 36-tap 多尺度星形表面模糊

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
    if (skinMask <= 0.08f) {
        return centerColor;
    }

    const float scales[3] = { 0.6f, 1.2f, 4.0f };
    float resScale = max(1.0f, (1.0f / max(texel.x, 1e-5f)) / 720.0f);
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

    // 剪映 blur3.material 实测值: valueFactor = 50.0（中频保边基准）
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

    // 剪映 blur4.material 实测值: valueFactor = 25.0（低频肤色基底）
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

// MARK: - Pass 8: 剪映 SmoothV12 blend2 (高低频线性光) + 局部去纹/美妆 + 调色 + Clarity fusion

kernel void jyFinalComposeKernel(
    texture2d<float, access::sample> warpedTex   [[texture(0)]],
    texture2d<float, access::sample> blendTex    [[texture(1)]],
    texture2d<float, access::sample> blur3Tex    [[texture(2)]],
    texture2d<float, access::sample> blur4Tex    [[texture(3)]],
    texture2d<float, access::sample> currGradTex [[texture(4)]],
    texture2d<float, access::write>  outTexture  [[texture(5)]],
    constant BeautyUniforms&         u           [[buffer(0)]],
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

    float4 preSample = blendTex.sample(linSampler, uv);   // .a = 方差 varColor
    float3 blur3RGB  = blur3Tex.sample(linSampler, uv).rgb;
    float3 blur4RGB  = blur4Tex.sample(linSampler, uv).rgb;

    float3 color = oriRGB;

    // 1. 剪映 SmoothV12 blend2 核心公式：方差保边 + PS Linear Light 高低频分离 + 0.6 拐点两段式磨皮
    if (u.skinSmoothing > 0.005f) {
        const float theta = 0.5f;
        float kMin = 1.0f - preSample.a / (preSample.a + theta);
        float smoothArea = skinMask * kMin;
        float smoothIntensity = clamp(u.skinSmoothing, 0.0f, 1.0f);

        // Step 1: 高低频线性光重建（抹平色斑光影，保留真实毛孔细节）
        float3 hColor = (preSample.rgb - blur3RGB) * 0.5f + 0.5f;
        float3 evenColor = clamp(blur4RGB + 2.0f * hColor - 1.0f, float3(0.0f), float3(1.0f));
        evenColor = mix(preSample.rgb, evenColor, smoothArea);

        // Step 2: 两段式柔肤（低强度偏保留质感，高强度平滑叠加低频基底）
        float smoothFactor = mix(0.3f, smoothIntensity - 0.3f, step(0.6f, smoothIntensity));
        evenColor = mix(evenColor, blur4RGB, smoothFactor * smoothArea);

        float finalIntensity = mix(smoothIntensity * 1.67f, 1.0f, step(0.6f, smoothIntensity));
        color = mix(oriRGB, evenColor, clamp(finalIntensity, 0.0f, 1.0f));
    }

    // 2. AI 精准去法令纹 / 淡黑眼圈 / 防染牙口红 / 元气腮红（复用 blur4 低频基底，比单 Pass 更干净）
    if (u.hasFace != 0) {
        float aspect = u.aspectRatio;

        if (u.nasolabialRemoval > 0.005f) {
            float foldRadius = max(0.018f, u.faceWidth * 0.070f);
            float dL1 = sdSegmentAspect(uv, u.leftFoldStart,  u.leftFoldMid,  aspect);
            float dL2 = sdSegmentAspect(uv, u.leftFoldMid,    u.leftFoldEnd,  aspect);
            float dR1 = sdSegmentAspect(uv, u.rightFoldStart, u.rightFoldMid, aspect);
            float dR2 = sdSegmentAspect(uv, u.rightFoldMid,   u.rightFoldEnd, aspect);
            float dFold = min(min(dL1, dL2), min(dR1, dR2));

            float foldMask = (1.0f - smoothstep(foldRadius * 0.12f, foldRadius, dFold)) * (0.35f + 0.65f * skinMask);
            if (foldMask > 0.001f) {
                float curLuma  = dot(color, float3(0.299f, 0.587f, 0.114f));
                float wideLuma = dot(blur4RGB, float3(0.299f, 0.587f, 0.114f));
                float grooveShadow = clamp(wideLuma - curLuma, 0.0f, 0.22f);
                float3 filled = mix(color, blur4RGB, u.nasolabialRemoval * 0.68f * foldMask);
                float lift = (grooveShadow * 1.45f + 0.055f * (1.0f - curLuma)) * u.nasolabialRemoval * foldMask;
                color = clamp(filled + float3(lift, lift * 0.96f, lift * 0.92f), 0.0f, 1.0f);
            }
        }

        if (u.darkCircleRemoval > 0.005f) {
            float eyeBagRadius = max(0.016f, u.faceWidth * 0.058f);
            float dEyeL = sdSegmentAspect(uv, u.leftUnderEyeInner,  u.leftUnderEyeOuter,  aspect);
            float dEyeR = sdSegmentAspect(uv, u.rightUnderEyeInner, u.rightUnderEyeOuter, aspect);
            float dEye = min(dEyeL, dEyeR);

            float underEyeMask = (1.0f - smoothstep(eyeBagRadius * 0.15f, eyeBagRadius, dEye)) * (0.35f + 0.65f * skinMask);
            if (underEyeMask > 0.001f) {
                float curLuma  = dot(color, float3(0.299f, 0.587f, 0.114f));
                float wideLuma = dot(blur4RGB, float3(0.299f, 0.587f, 0.114f));
                float shadowDiff = clamp(wideLuma - curLuma, 0.0f, 0.18f);
                float3 smoothed = mix(color, blur4RGB, u.darkCircleRemoval * 0.55f * underEyeMask);
                float lift = (shadowDiff * 1.20f + 0.045f * (1.0f - curLuma)) * u.darkCircleRemoval * underEyeMask;
                color = clamp(smoothed + float3(lift * 1.06f, lift * 0.98f, lift * 0.88f), 0.0f, 1.0f);
            }
        }

        if (u.lipstick > 0.005f && u.mouthRadius.x > 0.005f && u.mouthRadius.y > 0.005f) {
            float2 mRel = (uv - u.mouthCenter) / max(u.mouthRadius, float2(0.008f));
            float mDist = length(mRel);
            if (mDist < 1.15f) {
                float lipArea = 1.0f - smoothstep(0.45f, 1.12f, mDist);
                float redness = color.r - max(color.g, color.b) * 0.92f;
                float luma = dot(color, float3(0.299f, 0.587f, 0.114f));
                float notTeeth = 1.0f - smoothstep(0.62f, 0.78f, min(color.r, min(color.g, color.b)));
                float notDarkCavity = smoothstep(0.14f, 0.28f, luma);
                float lipColorMask = smoothstep(0.02f, 0.14f, redness) * notTeeth * notDarkCavity;
                float lipMask = lipArea * lipColorMask * u.lipstick * 0.62f;

                float3 lipTint = float3(0.86f, 0.24f, 0.32f);
                float3 tinted = mix(color, color * 0.45f + lipTint * 0.55f, lipMask);
                color = clamp(tinted, 0.0f, 1.0f);
            }
        }

        if (u.blusher > 0.005f) {
            float blushRad = max(0.045f, u.faceWidth * 0.22f);
            float dBL = distAspect(uv, u.leftBlushCenter, aspect);
            float dBR = distAspect(uv, u.rightBlushCenter, aspect);
            float dBlush = min(dBL, dBR);
            if (dBlush < blushRad) {
                float bMask = (1.0f - smoothstep(0.0f, blushRad, dBlush));
                bMask = bMask * bMask * skinMask * u.blusher * 0.34f;
                float3 blushColor = float3(0.96f, 0.48f, 0.52f);
                color = clamp(mix(color, color * 0.62f + blushColor * 0.38f, bMask), 0.0f, 1.0f);
            }
        }
    }

    // 3. 肤色通透美白
    if (u.skinWhitening > 0.005f) {
        color = applyWhiteningCurve(color, u.skinWhitening);
    }

    // 4. 红润气色
    if (u.rosyComplexion > 0.005f) {
        color.r = min(1.0f, color.r * (1.0f + u.rosyComplexion * 0.055f));
        color.g = min(1.0f, color.g * (1.0f - u.rosyComplexion * 0.008f));
        color.b = min(1.0f, color.b * (1.0f - u.rosyComplexion * 0.012f));
        color = applySaturationVibrance(color, 0.0f, u.rosyComplexion * 0.26f);
    }

    // 5. 6 款口播色彩滤镜预设
    color = applyColorFilterPreset(color, u.filterPreset);

    // 6. 剪映 ClarityAndFoundation fusion 防闪烁时域清晰度（面部皮肤自动降权 40%）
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
