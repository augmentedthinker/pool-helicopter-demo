#version 300 es
precision highp float;

in vec2 vUV;
out vec4 fragColor;

uniform sampler2D uTex;
uniform vec2 uTexel;
uniform int uMode;
uniform float uSpread;

void main() {
    if (uMode == 0) {
        vec3 c = texture(uTex, vUV).rgb;
        float lum = dot(c, vec3(0.2126, 0.7152, 0.0722));
        float knee = smoothstep(1.25, 3.5, lum);
        vec3 outC = c * knee * 0.65;
        float redExcess = max(0.0, c.r - max(c.g, c.b) * 1.55 - 0.52);
        outC += vec3(1.0, 0.07, 0.04) * redExcess * 0.48;
        fragColor = vec4(min(outC, vec3(6.0)), 1.0);
    } else if (uMode == 1 || uMode == 2) {
        vec2 dir = (uMode == 1) ? vec2(uTexel.x * uSpread, 0.0) : vec2(0.0, uTexel.y * uSpread);
        vec3 sum = texture(uTex, vUV).rgb * 0.227027;
        float w[4] = float[4](0.1945946, 0.1216216, 0.054054, 0.016216);
        for (int i = 1; i <= 4; ++i) {
            vec2 off = dir * float(i);
            sum += texture(uTex, vUV + off).rgb * w[i - 1];
            sum += texture(uTex, vUV - off).rgb * w[i - 1];
        }
        fragColor = vec4(sum, 1.0);
    } else if (uMode == 3) {
        vec3 c = texture(uTex, vUV).rgb;
        float lum = dot(c, vec3(0.2126, 0.7152, 0.0722));
        float mask = smoothstep(2.5, 7.2, lum);
        vec3 tint = mix(vec3(1.0, 0.16, 0.12), vec3(0.68, 0.86, 1.0), smoothstep(0.25, 0.85, c.b / max(c.r, 0.001)));
        fragColor = vec4(min(c * mask * tint * 0.40, vec3(4.2)), 1.0);
    } else {
        vec2 dir = vec2(uTexel.x * uSpread, 0.0);
        vec3 sum = texture(uTex, vUV).rgb * 0.18;
        float w[5] = float[5](0.16, 0.12, 0.08, 0.04, 0.01);
        for (int i = 1; i <= 5; ++i) {
            vec2 off = dir * float(i);
            sum += texture(uTex, vUV + off).rgb * w[i - 1];
            sum += texture(uTex, vUV - off).rgb * w[i - 1];
        }
        fragColor = vec4(sum, 1.0);
    }
}
