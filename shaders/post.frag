#version 300 es
precision highp float;

in vec2 vUV;
out vec4 fragColor;

uniform sampler2D uScene;
uniform sampler2D uBloom;
uniform sampler2D uStreak;
uniform sampler2D uDefocus;
uniform vec2 uRes;
uniform float uTime;
uniform int uFrame;
uniform float uBreachBlur;
uniform float uWetAmount;
uniform float uUnderFactor;
uniform float uFadeIn;

float hash21(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

vec3 lensDroplets(vec2 uv, float wetAmount, float t) {
    if (wetAmount <= 0.001) return vec3(0.0);
    vec2 aspect = vec2(uRes.x / uRes.y, 1.0);
    vec2 offset = vec2(0.0);
    float specMask = 0.0;
    float centerClear = smoothstep(0.20, 0.54, length((uv - vec2(0.50, 0.54)) * vec2(1.05, 1.15)));

    for (int layer = 0; layer < 2; ++layer) {
        float scale = (layer == 0) ? 6.8 : 14.0;
        vec2 p = uv * aspect * scale;
        float fallSpeed = (layer == 0) ? 0.46 : 0.15;
        vec2 id = floor(p);
        vec2 gv = fract(p) - 0.5;
        float rnd = hash21(id + float(layer) * 37.1);
        float rnd2 = hash21(id * 1.73 + 19.4);
        if (rnd > 0.48) {
            float slide = fract(rnd2 + max(0.0, t - 5.5) * fallSpeed * (0.38 + 0.72 * rnd));
            float xWobble = sin(slide * 13.0 + rnd * 20.0) * 0.10;
            vec2 dropPos = vec2(xWobble + (rnd - 0.72) * 0.34, 0.42 - slide * 0.84);
            vec2 d = gv - dropPos;
            d.y *= 0.74;
            float r = length(d);
            float rad = mix(0.085, 0.18, rnd2) * (layer == 0 ? 1.0 : 0.68);
            float drop = smoothstep(rad, rad * 0.22, r);
            float trailY = clamp((gv.y - dropPos.y) * 2.4, 0.0, 1.0);
            float trail = smoothstep(rad * 0.42, 0.0, abs(gv.x - dropPos.x)) * (1.0 - trailY) * step(dropPos.y, gv.y) * 0.22;
            float w = wetAmount * (0.22 + 0.78 * centerClear);
            offset += (d / max(r, 0.01)) * (drop * 0.020 + trail * 0.005) * w;
            specMask += drop * w * smoothstep(rad * 0.85, rad * 0.35, r);
        }
    }
    return vec3(offset, clamp(specMask, 0.0, 1.0));
}

vec3 acesFilm(vec3 x) {
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

void main() {
    vec2 uv = vUV;
    vec3 dropData = lensDroplets(uv, uWetAmount, uTime);
    vec2 sampleUV = clamp(uv + dropData.xy, 0.001, 0.999);

    vec2 fromCenter = sampleUV - 0.5;
    float dist2 = dot(fromCenter, fromCenter);
    float ca = (0.0015 + 0.0034 * uUnderFactor + 0.0022 * dropData.z + 0.004 * uBreachBlur) * dist2;

    vec3 sharp;
    sharp.r = texture(uScene, clamp(sampleUV + fromCenter * ca, 0.001, 0.999)).r;
    sharp.g = texture(uScene, sampleUV).g;
    sharp.b = texture(uScene, clamp(sampleUV - fromCenter * ca, 0.001, 0.999)).b;

    vec3 defocused = texture(uDefocus, sampleUV).rgb;
    float blurMix = clamp(uBreachBlur * 0.58 + dropData.z * 0.20, 0.0, 0.68);
    vec3 col = mix(sharp, defocused, blurMix);

    vec3 bloom = texture(uBloom, sampleUV).rgb;
    vec3 streak = texture(uStreak, sampleUV).rgb;

    col += bloom * 0.38 + streak * 0.58;
    col += dropData.z * (bloom * 0.72 + vec3(0.05, 0.06, 0.08)) * 0.30;

    float exposure = mix(1.08, 1.15, uUnderFactor);
    col *= exposure;
    col = acesFilm(col);

    col = pow(max(col, vec3(0.0)), vec3(1.04, 1.02, 1.00));
    float lum = dot(col, vec3(0.2126, 0.7152, 0.0722));
    col *= mix(vec3(0.90, 0.97, 1.06), vec3(1.01, 1.00, 0.99), smoothstep(0.0, 0.38, lum));

    float vig = 1.0 - dot(fromCenter * vec2(1.08, 1.25), fromCenter * vec2(1.08, 1.25)) * 0.52;
    col *= clamp(vig, 0.42, 1.0);

    float grain = hash21(gl_FragCoord.xy + vec2(float(uFrame) * 19.31, float(uFrame) * 37.17)) - 0.5;
    col += grain * 0.011;

    col = pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2));
    col *= uFadeIn;

    fragColor = vec4(col, 1.0);
}
