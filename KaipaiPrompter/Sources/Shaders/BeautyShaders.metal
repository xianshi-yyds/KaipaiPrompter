#include <metal_stdlib>
using namespace metal;

// MARK: - Swift <-> Metal 共享参数结构（严格 8/16 字节对齐，禁止使用 float3）

struct BeautyUniforms {
    // Row 0: 基础美颜强度
    float skinSmoothing;      // 磨皮柔肤 0..1
    float skinWhitening;      // 肤色美白 0..1
    float rosyComplexion;     // 红润气色 0..1
    float clarity;            // 五官清晰 0..1

    // Row 1: 五官美型与局部去纹
    float faceSlimming;       // AI 瘦脸 0..1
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

// MARK: - 几何与色彩辅助函数

static inline float distAspect(float2 a, float2 b, float aspect) {
    float2 d = a - b;
    d.x *= aspect;
    return length(d);
}

/// 线段有向距离（横纵比校正，用于精准生成法令纹与泪沟柔和胶囊蒙版）
static inline float sdSegmentAspect(float2 p, float2 a, float2 b, float aspect) {
    float2 pa = p - a;
    float2 ba = b - a;
    pa.x *= aspect;
    ba.x *= aspect;
    float denom = max(dot(ba, ba), 1e-6f);
    float h = clamp(dot(pa, ba) / denom, 0.0f, 1.0f);
    return length(pa - ba * h);
}

/// 大眼径向平滑放大（逆向 UV 采样：拉近眼中心使眼睛自然放大，C1 平滑边界绝不拉弯眼镜框/眉毛）
static inline float2 warpEyeEnlarge(float2 uv, float2 center, float radius, float strength, float aspect) {
    if (strength <= 0.001f || radius <= 0.001f) {
        return uv;
    }
    float d = distAspect(uv, center, aspect);
    if (d >= radius) {
        return uv;
    }
    float norm = d / radius;
    float falloff = 1.0f - norm * norm;
    float scale = 1.0f - (strength * 0.28f) * (falloff * falloff);
    return center + (uv - center) * scale;
}

/// 瘦脸定向液化内推（移植 GPUPixel FaceReshapeFilter 二次衰减公式，逆向 UV 采样使下颌/颧骨自然向鼻中线收窄）
static inline float2 warpCheekSlim(float2 uv, float2 anchor, float2 target, float radius, float strength, float aspect) {
    if (strength <= 0.001f || radius <= 0.001f) {
        return uv;
    }
    float d = distAspect(uv, anchor, aspect);
    if (d >= radius) {
        return uv;
    }
    float norm = d / radius;
    float weight = 1.0f - norm * norm;
    weight = weight * weight;
    float2 pullDir = target - anchor;
    // 逆向采样：输出像素向反方向取样，使视觉上脸颊轮廓向鼻中线收紧
    return uv - pullDir * (weight * strength * 0.16f);
}

/// 软羽化 YCbCr 肤色概率遮罩（只磨皮肤、保护头发/眉毛/眼镜/衣物/背景清晰度）
static inline float computeSkinMask(float3 rgb) {
    float cb = -0.168736f * rgb.r - 0.331264f * rgb.g + 0.500000f * rgb.b + 0.5f;
    float cr =  0.500000f * rgb.r - 0.418688f * rgb.g - 0.081312f * rgb.b + 0.5f;
    float cbMask = smoothstep(0.28f, 0.36f, cb) * (1.0f - smoothstep(0.49f, 0.56f, cb));
    float crMask = smoothstep(0.50f, 0.54f, cr) * (1.0f - smoothstep(0.67f, 0.74f, cr));
    float luma = dot(rgb, float3(0.299f, 0.587f, 0.114f));
    float lumaMask = smoothstep(0.10f, 0.24f, luma);
    return clamp(cbMask * crMask * lumaMask, 0.0f, 1.0f);
}

/// 商业美颜经典的对数肤色提亮曲线（提亮中间调肤色通透感，同时保护高光不过曝）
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
        // 清透自然
        float3 c = (rgb - 0.5f) * 1.035f + 0.508f;
        return applySaturationVibrance(clamp(c, 0.0f, 1.0f), 0.03f, 0.06f);
    } else if (preset == 2) {
        // 冷白皮：去黄提透 + 轻微冷粉高光
        float3 lifted = applyWhiteningCurve(rgb, 0.36f);
        lifted.r *= 0.995f;
        lifted.g *= 0.998f;
        lifted.b = min(1.0f, lifted.b * 1.045f + 0.012f);
        return clamp(lifted, 0.0f, 1.0f);
    } else if (preset == 3) {
        // 奶油肌：柔和低反差暖奶调
        float3 c = rgb * 0.95f + 0.032f;
        c.r = min(1.0f, c.r * 1.028f);
        c.g = min(1.0f, c.g * 1.012f);
        c.b *= 0.975f;
        return clamp(c, 0.0f, 1.0f);
    } else if (preset == 4) {
        // 元气蜜桃：暖粉红润通透
        float3 c = applyWhiteningCurve(rgb, 0.20f);
        c.r = min(1.0f, c.r * 1.045f + 0.008f);
        c.g = min(1.0f, c.g * 0.992f);
        c.b = min(1.0f, c.b * 1.015f);
        return applySaturationVibrance(clamp(c, 0.0f, 1.0f), 0.02f, 0.14f);
    } else if (preset == 5) {
        // 高级感知识博主色调：S 曲线微对比 + 沉稳低饱和
        float3 s = rgb * rgb * (3.0f - 2.0f * rgb);
        float3 c = mix(rgb, s, 0.18f);
        c.b = min(1.0f, c.b * 1.02f);
        return applySaturationVibrance(clamp(c, 0.0f, 1.0f), -0.05f, 0.04f);
    }
    return rgb;
}

// MARK: - 主零拷贝美颜 Compute Kernel（单 Pass 完成形变 + 保边磨皮 + 去法令纹 + 淡黑眼圈 + 美妆 + 调色）

kernel void beautyRetouchKernel(
    texture2d<float, access::sample> inTexture  [[texture(0)]],
    texture2d<float, access::write>  outTexture [[texture(1)]],
    constant BeautyUniforms&         u          [[buffer(0)]],
    uint2                            gid        [[thread_position_in_grid]]
) {
    uint w = outTexture.get_width();
    uint h = outTexture.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texel = float2(1.0f / float(w), 1.0f / float(h));
    float2 uv = (float2(gid) + 0.5f) * texel;

    // 对比原图或总开关关闭：0 损耗直通
    if (u.isEnabled < 0.5f) {
        float4 raw = inTexture.sample(linSampler, uv);
        outTexture.write(raw, gid);
        return;
    }

    // 1. AI 五官实时液化形变（大眼 + 瘦脸 + 轻微 V 脸下巴收窄）
    float2 warpedUV = uv;
    if (u.hasFace != 0) {
        float aspect = u.aspectRatio;
        if (u.eyeEnlarging > 0.005f) {
            float eRad = max(0.03f, u.eyeRadius * 1.65f);
            warpedUV = warpEyeEnlarge(warpedUV, u.leftEyeCenter, eRad, u.eyeEnlarging, aspect);
            warpedUV = warpEyeEnlarge(warpedUV, u.rightEyeCenter, eRad, u.eyeEnlarging, aspect);
        }
        if (u.faceSlimming > 0.005f) {
            float cheekRad = max(0.08f, u.faceWidth * 0.44f);
            float jawRad   = max(0.07f, u.faceWidth * 0.38f);
            warpedUV = warpCheekSlim(warpedUV, u.leftCheekAnchor,  u.noseCenter, cheekRad, u.faceSlimming * 0.85f, aspect);
            warpedUV = warpCheekSlim(warpedUV, u.rightCheekAnchor, u.noseCenter, cheekRad, u.faceSlimming * 0.85f, aspect);
            warpedUV = warpCheekSlim(warpedUV, u.leftJawAnchor,    u.noseCenter, jawRad,   u.faceSlimming * 1.05f, aspect);
            warpedUV = warpCheekSlim(warpedUV, u.rightJawAnchor,   u.noseCenter, jawRad,   u.faceSlimming * 1.05f, aspect);
        }
        warpedUV = clamp(warpedUV, float2(0.001f), float2(0.999f));
    }

    float4 centerSample = inTexture.sample(linSampler, warpedUV);
    float3 origRGB = centerSample.rgb;
    float3 color = origRGB;

    // 2. GPUPixel 级高质感双边保边磨皮（13 点硬件双线性采样 + YCbCr 肤色保护 + 高频细节保留）
    bool needsLocalSmooth = (u.skinSmoothing > 0.005f)
        || (u.clarity > 0.005f)
        || (u.hasFace != 0 && (u.nasolabialRemoval > 0.005f || u.darkCircleRemoval > 0.005f));

    float3 smoothRGB = origRGB;
    float3 wideSmoothRGB = origRGB;

    if (needsLocalSmooth) {
        // 自适应采样半径：1080p 与 4K 自动按分辨率等比缩放，保证不同清晰度磨皮质感一致
        float resScale = float(w) / 1080.0f;
        float rInner = (1.9f + u.skinSmoothing * 1.4f) * resScale;
        float rOuter = (4.2f + u.skinSmoothing * 3.4f) * resScale;

        // 颜色保边阈值：颜色差异大（眉毛、睫毛、眼镜框、鼻翼线）权重迅速降为 0，绝不发糊！
        float invColorSigma = 1.0f / max(0.004f, (0.045f + u.skinSmoothing * 0.055f) * (0.045f + u.skinSmoothing * 0.055f));

        float3 bilateralSum = origRGB;
        float  bilateralW   = 1.0f;
        float3 wideSum      = origRGB;
        float  wideW        = 1.0f;

        const float2 innerOffsets[4] = {
            float2( 1.0f,  0.0f), float2(-1.0f,  0.0f),
            float2( 0.0f,  1.0f), float2( 0.0f, -1.0f)
        };
        const float2 outerOffsets[8] = {
            float2( 0.707f,  0.707f), float2(-0.707f,  0.707f),
            float2( 0.707f, -0.707f), float2(-0.707f, -0.707f),
            float2( 1.0f,    0.0f),   float2(-1.0f,    0.0f),
            float2( 0.0f,    1.0f),   float2( 0.0f,   -1.0f)
        };

        for (int i = 0; i < 4; ++i) {
            float3 s = inTexture.sample(linSampler, warpedUV + innerOffsets[i] * rInner * texel).rgb;
            float3 diff = s - origRGB;
            float d2 = dot(diff, diff);
            float wB = 0.85f * exp(-d2 * invColorSigma);
            bilateralSum += s * wB;
            bilateralW   += wB;

            float wWide = 0.85f * exp(-d2 * (invColorSigma * 0.25f));
            wideSum += s * wWide;
            wideW   += wWide;
        }

        for (int i = 0; i < 8; ++i) {
            float3 s = inTexture.sample(linSampler, warpedUV + outerOffsets[i] * rOuter * texel).rgb;
            float3 diff = s - origRGB;
            float d2 = dot(diff, diff);
            float wB = 0.55f * exp(-d2 * invColorSigma);
            bilateralSum += s * wB;
            bilateralW   += wB;

            float wWide = 0.65f * exp(-d2 * (invColorSigma * 0.22f));
            wideSum += s * wWide;
            wideW   += wWide;
        }

        smoothRGB = bilateralSum / bilateralW;
        wideSmoothRGB = wideSum / wideW;

        if (u.skinSmoothing > 0.005f) {
            float skinMask = computeSkinMask(origRGB);
            // 皮肤区域强柔化，非皮肤区域保留原图清晰质感；叠加微弱高频质感回填避免塑料假面
            float blendFactor = u.skinSmoothing * (0.18f + 0.74f * skinMask);
            float3 baseSmooth = mix(origRGB, smoothRGB, blendFactor);
            float3 highPass = origRGB - smoothRGB;
            float microDetail = clamp(1.0f - u.skinSmoothing * 0.55f, 0.20f, 0.55f);
            color = clamp(baseSmooth + highPass * (microDetail * 0.28f), 0.0f, 1.0f);
        }
    }

    // 3. AI 精准去法令纹 & 淡化黑眼圈（选择性填平暗影沟壑，不产生发白假条）
    if (u.hasFace != 0) {
        float aspect = u.aspectRatio;
        float skinMask = computeSkinMask(origRGB);

        // 3A. 去法令纹（左右鼻翼外缘 -> 颊侧弧 -> 嘴角外缘胶囊羽化遮罩）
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
                float wideLuma = dot(wideSmoothRGB, float3(0.299f, 0.587f, 0.114f));
                // 法令纹阴影沟壑比周围面颊暗，精准提取暗沟差值做光学填平 + 局部柔滑
                float grooveShadow = clamp(wideLuma - curLuma, 0.0f, 0.22f);
                float3 filled = mix(color, wideSmoothRGB, u.nasolabialRemoval * 0.68f * foldMask);
                float lift = (grooveShadow * 1.45f + 0.055f * (1.0f - curLuma)) * u.nasolabialRemoval * foldMask;
                color = clamp(filled + float3(lift, lift * 0.96f, lift * 0.92f), 0.0f, 1.0f);
            }
        }

        // 3B. 淡化黑眼圈/泪沟
        if (u.darkCircleRemoval > 0.005f) {
            float eyeBagRadius = max(0.016f, u.faceWidth * 0.058f);
            float dEyeL = sdSegmentAspect(uv, u.leftUnderEyeInner,  u.leftUnderEyeOuter,  aspect);
            float dEyeR = sdSegmentAspect(uv, u.rightUnderEyeInner, u.rightUnderEyeOuter, aspect);
            float dEye = min(dEyeL, dEyeR);

            float underEyeMask = (1.0f - smoothstep(eyeBagRadius * 0.15f, eyeBagRadius, dEye)) * (0.35f + 0.65f * skinMask);
            if (underEyeMask > 0.001f) {
                float curLuma  = dot(color, float3(0.299f, 0.587f, 0.114f));
                float wideLuma = dot(wideSmoothRGB, float3(0.299f, 0.587f, 0.114f));
                float shadowDiff = clamp(wideLuma - curLuma, 0.0f, 0.18f);
                float3 smoothed = mix(color, wideSmoothRGB, u.darkCircleRemoval * 0.55f * underEyeMask);
                float lift = (shadowDiff * 1.20f + 0.045f * (1.0f - curLuma)) * u.darkCircleRemoval * underEyeMask;
                // 微暖提亮中和黑眼圈发青色调
                color = clamp(smoothed + float3(lift * 1.06f, lift * 0.98f, lift * 0.88f), 0.0f, 1.0f);
            }
        }

        // 3C. 自然防染牙口红（椭圆嘴唇区 + 红度门控，说话露齿时自动避开洁白牙齿！）
        if (u.lipstick > 0.005f && u.mouthRadius.x > 0.005f && u.mouthRadius.y > 0.005f) {
            float2 mRel = (warpedUV - u.mouthCenter) / max(u.mouthRadius, float2(0.008f));
            float mDist = length(mRel);
            if (mDist < 1.15f) {
                float lipArea = 1.0f - smoothstep(0.45f, 1.12f, mDist);
                // 唇色自然偏红（r > g），白牙或暗口腔自动压低权重
                float redness = color.r - max(color.g, color.b) * 0.92f;
                float luma = dot(color, float3(0.299f, 0.587f, 0.114f));
                float notTeeth = 1.0f - smoothstep(0.62f, 0.78f, min(color.r, min(color.g, color.b)));
                float notDarkCavity = smoothstep(0.14f, 0.28f, luma);
                float lipColorMask = smoothstep(0.02f, 0.14f, redness) * notTeeth * notDarkCavity;
                float lipMask = lipArea * lipColorMask * u.lipstick * 0.62f;

                float3 lipTint = float3(0.86f, 0.24f, 0.32f);
                // 柔光/正片叠底混合，保留真实唇纹与高光
                float3 tinted = mix(color, color * 0.45f + lipTint * 0.55f, lipMask);
                color = clamp(tinted, 0.0f, 1.0f);
            }
        }

        // 3D. 元气苹果肌腮红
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

    // 4. 肤色通透美白
    if (u.skinWhitening > 0.005f) {
        color = applyWhiteningCurve(color, u.skinWhitening);
    }

    // 5. 红润气色（自然暖粉 + 智能自然饱和度）
    if (u.rosyComplexion > 0.005f) {
        color.r = min(1.0f, color.r * (1.0f + u.rosyComplexion * 0.055f));
        color.g = min(1.0f, color.g * (1.0f - u.rosyComplexion * 0.008f));
        color.b = min(1.0f, color.b * (1.0f - u.rosyComplexion * 0.012f));
        color = applySaturationVibrance(color, 0.0f, u.rosyComplexion * 0.26f);
    }

    // 6. 6 款口播色彩滤镜预设
    color = applyColorFilterPreset(color, u.filterPreset);

    // 7. 五官微锐化清晰度（只增强边缘细节，不把皮肤噪点拉粗糙）
    if (u.clarity > 0.005f && needsLocalSmooth) {
        float3 detail = origRGB - smoothRGB;
        float skinMask = computeSkinMask(origRGB);
        // 眼睛、眉毛、头发、眼镜框等非皮肤边缘锐化更强，皮肤区域轻微克制
        float edgeGain = u.clarity * (0.68f - 0.38f * skinMask);
        color = clamp(color + detail * edgeGain, 0.0f, 1.0f);
    }

    outTexture.write(float4(color, 1.0f), gid);
}

// MARK: - 0.1ms 全屏 Aspect-Fill 零拷贝预览渲染着色器（彻底取代 CoreImage 预览开销）

struct PreviewVertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct PreviewScaleUniforms {
    float2 uvScale;   // Aspect-Fill 裁剪缩放因子 (<= 1.0)
    float2 uvOffset;  // 居中偏移
};

vertex PreviewVertexOut previewVertexShader(
    uint vertexID [[vertex_id]],
    constant PreviewScaleUniforms& p [[buffer(0)]]
) {
    const float2 positions[4] = {
        float2(-1.0f,  1.0f),  // Top-Left
        float2( 1.0f,  1.0f),  // Top-Right
        float2(-1.0f, -1.0f),  // Bottom-Left
        float2( 1.0f, -1.0f)   // Bottom-Right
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
