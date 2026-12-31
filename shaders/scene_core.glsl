#version 300 es
precision highp float;

in vec2 vUV;
out vec4 fragColor;

uniform vec2 uRes;
uniform float uTime;
uniform int uFrame;
uniform float uWeight;
uniform vec2 uJitter;
uniform int uQuality;         // 2 = Cinema / Identical Benchmark, 1 = Real-Time Optimized

uniform sampler2D uSkyTex;
uniform float uHasSkyTex;
uniform sampler2D uMetalTex;
uniform float uHasMetalTex;

// Interactive "Enter the Scene" camera uniforms (0 = Directed Cinema Cut, 1 = Live User Control)
uniform float uInteractive;
uniform float uUserYaw;
uniform float uUserPitch;
uniform float uUserEyeY;
uniform vec2 uUserPosXZ;

#define PI 3.14159265359

float hash12(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

float noise2(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(hash12(i + vec2(0.0, 0.0)), hash12(i + vec2(1.0, 0.0)), u.x),
        mix(hash12(i + vec2(0.0, 1.0)), hash12(i + vec2(1.0, 1.0)), u.x),
        u.y
    );
}

float fbm2(vec2 p) {
    float v = 0.0, a = 0.5;
    mat2 m = mat2(0.80, 0.60, -0.60, 0.80);
    for (int i = 0; i < 4; ++i) {
        v += a * noise2(p);
        p = m * p * 2.03 + vec2(17.1, 31.7);
        a *= 0.5;
    }
    return v;
}

mat2 rot2(float a) {
    float c = cos(a), s = sin(a);
    return mat2(c, -s, s, c);
}

float smin(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}

float sdRoundBox(vec3 p, vec3 b, float r) {
    vec3 q = abs(p) - b;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - r;
}

float sdCapsule(vec3 p, vec3 a, vec3 b, float r) {
    vec3 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
    return length(pa - ba * h) - r;
}

float sdEllipsoid(vec3 p, vec3 r) {
    float k0 = length(p / r);
    float k1 = length(p / (r * r));
    return k0 * (k0 - 1.0) / max(k1, 1e-4);
}

float sdCylinderY(vec3 p, float h, float r) {
    vec2 d = abs(vec2(length(p.xz), p.y)) - vec2(r, h);
    return min(max(d.x, d.y), 0.0) + length(max(d, 0.0));
}

float sdTorusZ(vec3 p, vec2 t) {
    vec2 q = vec2(length(p.xy) - t.x, p.z);
    return length(q) - t.y;
}

// ---------------- Shared Shot Choreography (Exact Sync Between Cinema & Live!) ----------------
struct ShotState {
    vec3 camPos;
    vec3 camTarget;
    vec3 heliPos;
    float heliYaw;
    float heliPitch;
    float heliRoll;
    vec3 searchOrigin;
    vec3 searchDir;
    float searchPower;
    float searchCosOuter;
    float searchCosInner;
    float downwash;
    float rotorAngle;
    float strobe;
};

ShotState getShotState(float t) {
    ShotState s;
    float tc = (uInteractive > 0.5) ? 10.0 : clamp(t, 0.0, 10.0);
    s.downwash = smoothstep(1.9, 6.2, tc);

    float approach = smoothstep(0.0, 5.4, tc);
    float eyeClose = smoothstep(5.8, 9.2, tc);
    float hoverBob = sin(t * 2.15) * 0.055 + sin(t * 4.8) * 0.015;
    float hoverSway = sin(t * 1.08) * 0.075;

    s.heliPos = vec3(
        mix(-1.5, 0.22, approach) + hoverSway,
        mix(mix(3.2, 1.38, approach), 1.08, eyeClose) + hoverBob,
        mix(mix(17.5, 10.6, approach), 9.15, eyeClose)
    );
    s.heliYaw   = -0.46 + sin(t * 0.85) * 0.025;
    s.heliPitch =  0.055 + sin(t * 1.65) * 0.012;
    s.heliRoll  = -0.038 + cos(t * 1.25) * 0.016;
    s.rotorAngle = t * 31.0;

    float stCycle = fract(t * 0.90);
    s.strobe = smoothstep(0.022, 0.0, abs(stCycle - 0.06)) + 0.80 * smoothstep(0.022, 0.0, abs(stCycle - 0.16));

    // Directed rise crosses y=0 cleanly at t=5.68s!
    float rise = smoothstep(5.10, 6.35, tc);
    float riseEase = rise * rise * (3.0 - 2.0 * rise);
    float swimBob = (1.0 - rise) * sin(t * 1.25) * 0.022 + rise * (sin(t * 2.55) * 0.026 + sin(t * 5.9) * 0.005);
    float shake = rise * 0.004 * (1.0 - uInteractive);
    vec3 camShake = vec3(sin(t * 37.0) * shake, cos(t * 43.0) * shake, 0.0);

    vec3 directedPos = vec3(
        mix(-0.25, 0.0, riseEase) + sin(t * 0.6) * 0.04 * (1.0 - rise * 0.5),
        mix(-0.48, 0.44, riseEase) + swimBob,
        mix(0.0, 0.55, riseEase)
    ) + camShake;

    vec3 freePos = vec3(uUserPosXZ.x, uUserEyeY + sin(t * 2.2) * 0.018, uUserPosXZ.y);
    s.camPos = mix(directedPos, freePos, uInteractive);

    vec3 localChin = vec3(-0.34, -0.84, -2.22);
    vec3 chinOff = localChin;
    chinOff.xz = rot2(-s.heliYaw) * chinOff.xz;
    s.searchOrigin = s.heliPos + chinOff;

    s.searchPower = smoothstep(1.80, 2.35, tc);
    vec3 sweepA = vec3(-3.8, -1.45, 5.2);
    vec3 sweepB = vec3( 3.6, -1.50, 2.6);
    vec3 lockPt = vec3(s.camPos.x, mix(-0.35, s.camPos.y - 0.34, riseEase), s.camPos.z + 0.35);

    float pSweep = smoothstep(2.00, 3.85, tc);
    float pLock  = smoothstep(3.92, 4.55, tc);
    vec3 searchTarget = mix(mix(sweepA, sweepB, pSweep), lockPt, pLock);
    searchTarget.xy += vec2(sin(t * 5.7), cos(t * 7.1)) * 0.036;

    s.searchDir = normalize(searchTarget - s.searchOrigin);
    s.searchCosOuter = cos(0.148);
    s.searchCosInner = cos(0.064);

    vec3 lookStill = vec3(-1.35, -0.05, 6.2);
    vec3 lookSweep = mix(vec3(-2.1, -0.55, 5.4), vec3(1.8, -0.60, 4.3), pSweep);
    vec3 lookUp    = vec3(-0.10, 0.48, 6.5);
    vec3 lookHeli  = s.heliPos + vec3(0.28, 0.12, -0.4);

    vec3 tgt = mix(lookStill, lookSweep, smoothstep(2.0, 2.55, tc) * (1.0 - smoothstep(3.85, 4.35, tc)));
    tgt = mix(tgt, lookUp, smoothstep(3.90, 4.50, tc) * (1.0 - smoothstep(5.12, 6.28, tc)));
    tgt = mix(tgt, lookHeli, smoothstep(5.12, 6.35, tc));
    s.camTarget = tgt;

    return s;
}

// ---------------- Water Surface Physics ----------------
float waterHeight(vec2 xz, float t, float downwash) {
    float h = 0.0;
    h += sin(dot(xz, vec2(1.55, 0.88)) + t * 1.65) * 0.017;
    h += sin(dot(xz, vec2(-1.05, 1.95)) - t * 2.10) * 0.013;
    h += sin(dot(xz, vec2(2.75, -1.85)) + t * 2.85) * 0.008;
    h += sin(dot(xz, vec2(-3.30, -2.10)) + t * 3.30) * 0.006;

    // Radial rotor downwash waves blasting outward from underneath the hovering skids!
    vec2 washCenter = vec2(0.18, 8.2);
    float d = length(xz - washCenter);
    float washEnv = downwash * exp(-d * 0.082);
    h += sin(d * 5.8 - t * 13.0) * 0.025 * washEnv;
    h += sin(d * 11.2 - t * 19.5 + sin(xz.x * 2.3)) * 0.012 * washEnv;

    float cap = (noise2(xz * 5.8 + vec2(t * 0.8, -t * 2.0)) - 0.5) * 0.012 * (0.45 + 1.20 * downwash);
    float micro = (noise2(xz * 15.0 + vec2(-t * 2.1, -t * 4.8)) - 0.5) * 0.005 * (0.35 + 1.40 * downwash);
    return h + cap + micro;
}

vec3 waterNormal(vec2 xz, float t, float downwash) {
    float e = 0.020;
    float hL = waterHeight(xz - vec2(e, 0.0), t, downwash);
    float hR = waterHeight(xz + vec2(e, 0.0), t, downwash);
    float hD = waterHeight(xz - vec2(0.0, e), t, downwash);
    float hU = waterHeight(xz + vec2(0.0, e), t, downwash);
    return normalize(vec3(hL - hR, 2.0 * e, hD - hU));
}

float waterCaustic(vec2 xz, float t, float downwash) {
    vec2 p1 = xz * 1.68 + vec2(t * 0.32, -t * 0.54);
    vec2 p2 = rot2(0.76) * xz * 2.38 + vec2(-t * 0.44, -t * 0.84 * (1.0 + downwash));
    float c1 = abs(sin(p1.x * 2.15 + sin(p1.y * 1.95 + t)) + cos(p1.y * 2.25 + cos(p1.x * 1.75 - t * 1.2)));
    float c2 = abs(sin(p2.x * 2.55 - cos(p2.y * 2.15 + t * 1.35)) + cos(p2.y * 2.05 + sin(p2.x * 2.45)));
    float net = pow(clamp(1.0 - min(c1, c2) * 0.44, 0.0, 1.0), 4.8);
    float net2 = pow(clamp(1.0 - (c1 + c2) * 0.24, 0.0, 1.0), 3.2);
    return net * 1.48 + net2 * 0.56;
}

// ---------------- 3D Stainless Pool Ladder SDF ----------------
float sdPoolLadder(vec3 p) {
    vec3 bc = p - vec3(-3.00, -0.35, 6.22);
    if (abs(bc.x) > 0.72 || abs(bc.y) > 1.45 || abs(bc.z) > 0.65) {
        return length(max(abs(bc) - vec3(0.60, 1.35, 0.55), 0.0)) + 0.08;
    }
    float rTube = 0.026;
    vec3 q = p - vec3(-3.00, 0.0, 6.08);
    q.x = abs(q.x) - 0.34;
    float railFront = sdCapsule(q, vec3(0.0, -1.52, 0.0), vec3(0.0, 0.66, 0.0), rTube);
    vec3 aq = q - vec3(0.0, 0.66, 0.22);
    float arch = 1e5;
    if (aq.y >= 0.0) {
        vec2 c2 = vec2(length(aq.yz) - 0.22, aq.x);
        arch = length(c2) - rTube;
    }
    float railBack = sdCapsule(q, vec3(0.0, 0.05, 0.44), vec3(0.0, 0.66, 0.44), rTube);
    float flange = sdCylinderY(q - vec3(0.0, 0.065, 0.44), 0.022, 0.062);
    float d = min(min(railFront, arch), min(railBack, flange));

    vec3 rq = p - vec3(-3.00, 0.0, 6.08);
    for (int i = 0; i < 4; ++i) {
        float ry = -0.34 - float(i) * 0.33;
        float rung = sdRoundBox(rq - vec3(0.0, ry, 0.0), vec3(0.32, 0.015, 0.036), 0.008);
        d = min(d, rung);
    }
    return d;
}

vec3 calcLadderNormal(vec3 p) {
    vec2 e = vec2(0.003, -0.003);
    return normalize(
        e.xyy * sdPoolLadder(p + e.xyy) +
        e.yyx * sdPoolLadder(p + e.yyx) +
        e.yxy * sdPoolLadder(p + e.yxy) +
        e.xxx * sdPoolLadder(p + e.xxx)
    );
}

// ---------------- Viewable-From-All-Sides 3D Tactical Helicopter SDF ----------------
vec2 sdHelicopter(vec3 wp, ShotState s) {
    vec3 p = wp - s.heliPos;
    p.xz = rot2(s.heliYaw) * p.xz;
    p.yz = rot2(s.heliPitch) * p.yz;
    p.xy = rot2(s.heliRoll) * p.xy;

    float bound = length(p - vec3(0.0, 0.15, 1.6)) - 7.3;
    if (bound > 0.5) return vec2(bound, 10.0);

    vec3 fp = p;
    float cabin = sdRoundBox(fp - vec3(0.0, -0.02, 0.25), vec3(0.88, 0.68, 1.72), 0.22);
    vec3 np = fp - vec3(0.0, -0.27, -1.78);
    np.y += max(0.0, -np.z) * 0.13;
    float nose = sdEllipsoid(np, vec3(0.78, 0.46, 1.32));
    vec3 cp = fp - vec3(0.0, 0.18, -1.12);
    cp.yz = rot2(-0.44) * cp.yz;
    float upperDeck = sdRoundBox(cp, vec3(0.76, 0.34, 0.94), 0.17);

    float body = smin(cabin, nose, 0.22);
    body = smin(body, upperDeck, 0.20);
    body = max(body, -(fp.y + 0.80));

    float cowling = sdRoundBox(fp - vec3(0.0, 0.78, 0.44), vec3(0.58, 0.31, 1.42), 0.15);
    body = smin(body, cowling, 0.15);

    float intakeL = sdCapsule(fp, vec3(-0.50, 0.83, -0.72), vec3(-0.48, 0.80, 0.72), 0.18);
    float intakeR = sdCapsule(fp, vec3( 0.50, 0.83, -0.72), vec3( 0.48, 0.80, 0.72), 0.18);
    body = smin(body, min(intakeL, intakeR), 0.08);

    float sponL = sdCapsule(fp, vec3(-0.98, -0.58, -0.50), vec3(-0.98, -0.58, 1.15), 0.12);
    float sponR = sdCapsule(fp, vec3( 0.98, -0.58, -0.50), vec3( 0.98, -0.58, 1.15), 0.12);
    body = smin(body, min(sponL, sponR), 0.09);

    float boomT = clamp((fp.z - 1.55) / 5.3, 0.0, 1.0);
    vec3 bp = fp - vec3(0.0, mix(0.24, 0.43, boomT), 1.55 + boomT * 5.3);
    float boom = length(bp.xy * vec2(1.22, 1.0)) - mix(0.43, 0.15, boomT);
    boom = max(boom, max(1.30 - fp.z, fp.z - 6.88));
    body = smin(body, boom, 0.18);

    vec3 tp = fp - vec3(0.0, 0.76, 6.55);
    tp.z -= tp.y * 0.44;
    float vfin = sdRoundBox(tp, vec3(0.075, 0.96, 0.46), 0.035);
    float shroud = sdTorusZ(fp.zyx - vec3(6.58, 0.58, 0.0), vec2(0.44, 0.09));
    float hstab = sdRoundBox(fp - vec3(0.0, 0.34, 5.18), vec3(1.24, 0.04, 0.22), 0.018);
    float endL  = sdRoundBox(fp - vec3(-1.24, 0.38, 5.20), vec3(0.03, 0.25, 0.20), 0.014);
    float endR  = sdRoundBox(fp - vec3( 1.24, 0.38, 5.20), vec3(0.03, 0.25, 0.20), 0.014);
    body = min(body, min(min(vfin, shroud), min(hstab, min(endL, endR))));

    vec2 res = vec2(body, 10.0);

    bool frontGlass = (fp.z < -0.58 && fp.z > -2.36 && fp.y > -0.14 && fp.y < 0.64 && abs(fp.x) > 0.042 && abs(fp.x) < 0.94);
    bool sideDoorG  = (fp.z >= -0.44 && fp.z < 0.35 && fp.y > -0.10 && fp.y < 0.54 && abs(fp.x) > 0.84);
    bool rearSideG  = (fp.z >= 0.48 && fp.z < 1.20 && fp.y > -0.02 && fp.y < 0.50 && abs(fp.x) > 0.82);
    if (frontGlass || sideDoorG || rearSideG) res = vec2(body, 11.0);

    float skidL = sdCapsule(fp, vec3(-1.10, -1.36, -1.96), vec3(-1.10, -1.36, 1.72), 0.052);
    float skidR = sdCapsule(fp, vec3( 1.10, -1.36, -1.96), vec3( 1.10, -1.36, 1.72), 0.052);
    float tipL  = sdCapsule(fp, vec3(-1.10, -1.36, -1.96), vec3(-1.10, -1.10, -2.32), 0.050);
    float tipR  = sdCapsule(fp, vec3( 1.10, -1.36, -1.96), vec3( 1.10, -1.10, -2.32), 0.050);
    float stepL = sdRoundBox(fp - vec3(-1.16, -1.12, -0.10), vec3(0.06, 0.02, 0.72), 0.01);
    float stepR = sdRoundBox(fp - vec3( 1.16, -1.12, -0.10), vec3(0.06, 0.02, 0.72), 0.01);
    float st1 = sdCapsule(fp, vec3(-1.08, -1.34, -0.78), vec3(-0.68, -0.74, -0.68), 0.044);
    float st2 = sdCapsule(fp, vec3( 1.08, -1.34, -0.78), vec3( 0.68, -0.74, -0.68), 0.044);
    float st3 = sdCapsule(fp, vec3(-1.08, -1.34,  0.88), vec3(-0.68, -0.74,  0.78), 0.044);
    float st4 = sdCapsule(fp, vec3( 1.08, -1.34,  0.88), vec3( 0.68, -0.74,  0.78), 0.044);
    float skids = min(min(min(skidL, skidR), min(tipL, tipR)), min(min(st1, st2), min(st3, st4)));
    skids = min(skids, min(stepL, stepR));

    float wireTop = sdRoundBox(fp - vec3(0.0, 0.92, -0.92), vec3(0.016, 0.22, 0.14), 0.008);
    float wireBot = sdRoundBox(fp - vec3(0.0, -0.88, -1.55), vec3(0.016, 0.16, 0.12), 0.008);
    float whipAnt = sdCapsule(fp, vec3(0.0, 0.65, 3.6), vec3(0.0, 1.48, 3.9), 0.016);

    float mast = sdCylinderY(fp - vec3(0.0, 1.38, -0.05), 0.42, 0.13);
    float swash = sdCylinderY(fp - vec3(0.0, 1.44, -0.05), 0.05, 0.26);
    float hub  = sdCylinderY(fp - vec3(0.0, 1.72, -0.05), 0.11, 0.36);

    float flir     = length(fp - vec3(0.34, -0.78, -2.02)) - 0.21;
    float lightCan = sdCapsule(fp, vec3(-0.34, -0.84, -1.80), vec3(-0.34, -0.84, -2.18), 0.17);
    float metal = min(min(skids, min(min(mast, swash), hub)), min(min(flir, lightCan), min(min(wireTop, wireBot), whipAnt)));
    if (metal < res.x) res = vec2(metal, 12.0);

    float lens = length(fp - vec3(-0.34, -0.84, -2.28)) - 0.145;
    if (lens < res.x) res = vec2(lens, 13.0);

    float navRed = length(fp - vec3(-1.14, 0.02, -0.45)) - 0.072;
    float strobeTop = length(fp - vec3(0.0, 1.74, 6.82)) - 0.090;
    float strobeBelly = length(fp - vec3(0.0, -0.84, 0.65)) - 0.072;
    float redLights = min(navRed, min(strobeTop, strobeBelly));
    if (redLights < res.x) res = vec2(redLights, 14.0);

    float navGreen = length(fp - vec3(1.14, 0.02, -0.45)) - 0.072;
    if (navGreen < res.x) res = vec2(navGreen, 15.0);

    return res;
}

vec3 calcHeliNormal(vec3 p, ShotState s) {
    vec2 e = vec2(0.006, -0.006);
    return normalize(
        e.xyy * sdHelicopter(p + e.xyy, s).x +
        e.yyx * sdHelicopter(p + e.yyx, s).x +
        e.yxy * sdHelicopter(p + e.yxy, s).x +
        e.xxx * sdHelicopter(p + e.xxx, s).x
    );
}

// ---------------- Pool & Rooftop Architecture (Full 360-degree basin for Enter the Scene!) ----------------
struct HitInfo {
    float t;
    vec3 pos;
    vec3 nrm;
    int mat;
};

vec2 intersectBox(vec3 ro, vec3 rd, vec3 bmin, vec3 bmax, out vec3 nNear) {
    vec3 invD = 1.0 / rd;
    vec3 t0s = (bmin - ro) * invD;
    vec3 t1s = (bmax - ro) * invD;
    vec3 tsmaller = min(t0s, t1s);
    vec3 tbigger  = max(t0s, t1s);
    float tNear = max(tsmaller.x, max(tsmaller.y, tsmaller.z));
    float tFar  = min(tbigger.x, min(tbigger.y, tbigger.z));
    nNear = -sign(rd) * step(tsmaller.yzx, tsmaller.xyz) * step(tsmaller.zxy, tsmaller.xyz);
    return vec2(tNear, tFar);
}

HitInfo tracePoolAndRoof(vec3 ro, vec3 rd, bool underwater) {
    HitInfo h;
    h.t = 1e5;
    h.mat = 0;

    if (rd.y < -1e-4) {
        float tf = (-1.65 - ro.y) / rd.y;
        if (tf > 0.001 && tf < h.t) {
            vec3 p = ro + rd * tf;
            if (p.x >= -5.25 && p.x <= 5.25 && p.z >= -4.55 && p.z <= 6.25) {
                h.t = tf; h.pos = p; h.nrm = vec3(0.0, 1.0, 0.0); h.mat = 1;
            }
        }
    }
    if (rd.z > 1e-4) {
        float tw = (6.2 - ro.z) / rd.z;
        if (tw > 0.001 && tw < h.t) {
            vec3 p = ro + rd * tw;
            if (p.x >= -5.25 && p.x <= 5.25 && p.y >= -1.66 && p.y <= 0.035) {
                h.t = tw; h.pos = p; h.nrm = vec3(0.0, 0.0, -1.0); h.mat = 1;
            }
        }
    }
    // Back pool wall Z = -4.5 (visible when Christopher turns 180 deg in Enter the Scene!)
    if (rd.z < -1e-4) {
        float tw = (-4.5 - ro.z) / rd.z;
        if (tw > 0.001 && tw < h.t) {
            vec3 p = ro + rd * tw;
            if (p.x >= -5.25 && p.x <= 5.25 && p.y >= -1.66 && p.y <= 0.12) {
                h.t = tw; h.pos = p; h.nrm = vec3(0.0, 0.0, 1.0); h.mat = 1;
            }
        }
    }
    if (rd.x < -1e-4) {
        float tw = (-5.2 - ro.x) / rd.x;
        if (tw > 0.001 && tw < h.t) {
            vec3 p = ro + rd * tw;
            if (p.z >= -4.55 && p.z <= 6.25 && p.y >= -1.66 && p.y <= 0.12) {
                h.t = tw; h.pos = p; h.nrm = vec3(1.0, 0.0, 0.0); h.mat = 1;
            }
        }
    }
    if (rd.x > 1e-4) {
        float tw = (5.2 - ro.x) / rd.x;
        if (tw > 0.001 && tw < h.t) {
            vec3 p = ro + rd * tw;
            if (p.z >= -4.55 && p.z <= 6.25 && p.y >= -1.66 && p.y <= 0.12) {
                h.t = tw; h.pos = p; h.nrm = vec3(-1.0, 0.0, 0.0); h.mat = 1;
            }
        }
    }

    // Continuous crimson infinity coping LED strip
    {
        vec3 n;
        vec2 bStrip = intersectBox(ro, rd, vec3(-5.22, 0.015, 6.17), vec3(5.22, 0.044, 6.23), n);
        if (bStrip.x > 0.001 && bStrip.x < bStrip.y && bStrip.x < h.t) {
            h.t = bStrip.x; h.pos = ro + rd * bStrip.x; h.nrm = n; h.mat = 5;
        }
    }

    if (!underwater || ro.y > -0.9) {
        vec3 n;
        vec2 bLip = intersectBox(ro, rd, vec3(-7.0, -0.25, 6.22), vec3(7.0, 0.058, 6.66), n);
        if (bLip.x > 0.001 && bLip.x < bLip.y && bLip.x < h.t) {
            h.t = bLip.x; h.pos = ro + rd * bLip.x; h.nrm = n; h.mat = 2;
        }
        vec2 bDeckL = intersectBox(ro, rd, vec3(-8.4, -0.2, -7.0), vec3(-5.2, 0.12, 6.66), n);
        if (bDeckL.x > 0.001 && bDeckL.x < bDeckL.y && bDeckL.x < h.t) {
            h.t = bDeckL.x; h.pos = ro + rd * bDeckL.x; h.nrm = n; h.mat = 2;
        }
        vec2 bDeckR = intersectBox(ro, rd, vec3(5.2, -0.2, -7.0), vec3(8.4, 0.12, 6.66), n);
        if (bDeckR.x > 0.001 && bDeckR.x < bDeckR.y && bDeckR.x < h.t) {
            h.t = bDeckR.x; h.pos = ro + rd * bDeckR.x; h.nrm = n; h.mat = 2;
        }
        vec2 bDeckB = intersectBox(ro, rd, vec3(-8.4, -0.2, -7.5), vec3(8.4, 0.12, -4.5), n);
        if (bDeckB.x > 0.001 && bDeckB.x < bDeckB.y && bDeckB.x < h.t) {
            h.t = bDeckB.x; h.pos = ro + rd * bDeckB.x; h.nrm = n; h.mat = 2;
        }
        vec2 bWallL = intersectBox(ro, rd, vec3(-8.8, 0.12, -4.5), vec3(-6.35, 4.4, 5.8), n);
        if (bWallL.x > 0.001 && bWallL.x < bWallL.y && bWallL.x < h.t) {
            h.t = bWallL.x; h.pos = ro + rd * bWallL.x; h.nrm = n; h.mat = 4;
        }
        vec2 bNeon1 = intersectBox(ro, rd, vec3(-6.36, 2.05, -0.8), vec3(-6.22, 2.17, 5.5), n);
        if (bNeon1.x > 0.001 && bNeon1.x < bNeon1.y && bNeon1.x < h.t) {
            h.t = bNeon1.x; h.pos = ro + rd * bNeon1.x; h.nrm = n; h.mat = 5;
        }
        vec2 bNeon2 = intersectBox(ro, rd, vec3(-6.36, 2.48, 0.6), vec3(-6.22, 2.60, 5.5), n);
        if (bNeon2.x > 0.001 && bNeon2.x < bNeon2.y && bNeon2.x < h.t) {
            h.t = bNeon2.x; h.pos = ro + rd * bNeon2.x; h.nrm = n; h.mat = 5;
        }
        vec2 bNeonV = intersectBox(ro, rd, vec3(-6.36, 1.35, 5.42), vec3(-6.22, 3.65, 5.56), n);
        if (bNeonV.x > 0.001 && bNeonV.x < bNeonV.y && bNeonV.x < h.t) {
            h.t = bNeonV.x; h.pos = ro + rd * bNeonV.x; h.nrm = n; h.mat = 5;
        }
        vec2 bPostR = intersectBox(ro, rd, vec3(5.6, 0.12, 6.26), vec3(5.74, 1.05, 6.40), n);
        if (bPostR.x > 0.001 && bPostR.x < bPostR.y && bPostR.x < h.t) {
            h.t = bPostR.x; h.pos = ro + rd * bPostR.x; h.nrm = n; h.mat = 2;
        }
    }

    vec3 nBox;
    vec2 ladB = intersectBox(ro, rd, vec3(-3.55, -1.60, 5.88), vec3(-2.45, 0.98, 6.66), nBox);
    if (ladB.y > 0.01 && ladB.x < ladB.y && ladB.x < h.t) {
        float tm = max(0.01, ladB.x);
        float tMax = min(h.t, ladB.y);
        int lSteps = (uQuality >= 2) ? 38 : 22;
        for (int i = 0; i < 38; ++i) {
            if (i >= lSteps) break;
            vec3 p = ro + rd * tm;
            float d = sdPoolLadder(p);
            if (d < 0.0028) {
                h.t = tm; h.pos = p; h.nrm = calcLadderNormal(p); h.mat = 6;
                break;
            }
            tm += max(d * 0.9, 0.007);
            if (tm > tMax) break;
        }
    }

    return h;
}

// ---------------- Lighting Helpers ----------------
const vec3 RED_NEON  = vec3(1.0, 0.048, 0.032);
const vec3 XENON     = vec3(0.82, 0.92, 1.0);
const vec3 POOL_CYAN = vec3(0.18, 0.85, 0.95);

vec3 evalRedNeonLight(vec3 pos, vec3 nrm, float t) {
    float flicker = 0.97 + 0.03 * sin(t * 25.0) * sin(t * 6.7);
    vec3 neonPt = vec3(-6.25, 2.35, clamp(pos.z, -0.5, 5.5));
    vec3 L1 = neonPt - pos;
    float d1 = length(L1);
    L1 /= max(d1, 0.001);
    float a1 = 1.0 / (1.0 + 0.065 * d1 + 0.018 * d1 * d1);
    float ndl1 = max(dot(nrm, L1), 0.0) * 0.85 + 0.15;

    vec3 stripPt = vec3(clamp(pos.x, -5.2, 5.2), 0.03, 6.20);
    vec3 L2 = stripPt - pos;
    float d2 = length(L2);
    L2 /= max(d2, 0.001);
    float a2 = 1.0 / (1.0 + 0.25 * d2 + 0.18 * d2 * d2);
    float ndl2 = max(dot(nrm, L2), 0.0) * 0.8 + 0.2;

    return RED_NEON * flicker * (2.8 * a1 * ndl1 + 1.9 * a2 * ndl2);
}

float evalSearchlightSpot(vec3 p, ShotState s, out vec3 Ldir, out float atten) {
    vec3 toP = p - s.searchOrigin;
    float d = length(toP);
    Ldir = -toP / max(d, 0.001);
    float cosA = dot(-Ldir, s.searchDir);
    float spot = smoothstep(s.searchCosOuter, s.searchCosInner, cosA);
    atten = 1.0 / (1.0 + 0.012 * d + 0.0020 * d * d);
    return spot * s.searchPower;
}

vec3 shadeChromeLadder(vec3 p, vec3 n, vec3 V, ShotState s, float t, bool submerged) {
    float fres = pow(1.0 - max(dot(n, V), 0.0), 3.2);
    vec3 col = vec3(0.06, 0.08, 0.10) * (0.4 + 0.6 * fres);
    vec3 Lneon = normalize(vec3(-5.8, 1.5, 5.8) - p);
    float spN = pow(max(dot(n, normalize(Lneon + V)), 0.0), 28.0);
    col += RED_NEON * (spN * 2.8 + 0.65 * max(dot(n, Lneon), 0.0));
    vec3 Lstrip = normalize(vec3(p.x, 0.03, 6.20) - p);
    col += RED_NEON * pow(max(dot(n, normalize(Lstrip + V)), 0.0), 22.0) * 1.4;
    vec3 Ls; float atten;
    float spot = evalSearchlightSpot(p, s, Ls, atten);
    col += XENON * (pow(max(dot(n, normalize(Ls + V)), 0.0), 42.0) * (0.5 + spot * 6.5) * atten + spot * atten * 0.8);
    if (submerged) {
        vec3 Lc = normalize(vec3(-1.1, -0.82, 6.18) - p);
        col += POOL_CYAN * max(dot(n, Lc), 0.0) * 0.35;
    } else {
        col += vec3(0.24, 0.34, 0.50) * pow(max(n.y, 0.0), 2.5) * (0.5 + 0.7 * fres);
    }
    return col;
}

vec3 shadePoolTile(vec3 p, vec3 n, vec3 V, ShotState s, float t, bool submerged) {
    if (abs(n.z + 1.0) < 0.2) {
        float dL1 = length(p.xy - vec2(-1.1, -0.82));
        float dL2 = length(p.xy - vec2( 2.7, -0.82));
        float dLamp = min(dL1, dL2);
        if (dLamp < 0.145) {
            if (dLamp < 0.105) {
                float core = smoothstep(0.105, 0.02, dLamp);
                return POOL_CYAN * (2.6 + 2.2 * core);
            }
            return vec3(0.12, 0.16, 0.20) + RED_NEON * 0.15;
        }
    }

    vec2 uv = (abs(n.y) > 0.5) ? p.xz : ((abs(n.z) > 0.5) ? p.xy : p.zy);
    vec2 tileScale = uv * 5.6;
    vec2 cell = floor(tileScale);
    vec2 f = fract(tileScale);

    float grout = smoothstep(0.032, 0.070, f.x) * smoothstep(0.032, 0.070, 1.0 - f.x)
                * smoothstep(0.032, 0.070, f.y) * smoothstep(0.032, 0.070, 1.0 - f.y);

    float rnd = hash12(cell);
    vec3 tileCol = mix(vec3(0.022, 0.054, 0.080), vec3(0.044, 0.092, 0.128), rnd);
    if (abs(n.y) < 0.5) {
        if (p.y > -0.26) tileCol = mix(tileCol, vec3(0.012, 0.020, 0.032), 0.78);
        else if (p.y < -1.32) tileCol = mix(tileCol, vec3(0.014, 0.026, 0.040), 0.55);
    }
    vec3 groutCol = vec3(0.008, 0.013, 0.019);
    vec3 albedo = mix(groutCol, tileCol, grout);

    vec3 nb = n;
    vec2 edgeGrad = (smoothstep(0.09, 0.04, f) - smoothstep(0.91, 0.96, f)) * 0.26;
    if (abs(n.y) > 0.5) nb = normalize(n + vec3(edgeGrad.x, 0.0, edgeGrad.y));
    else if (abs(n.z) > 0.5) nb = normalize(n + vec3(edgeGrad.x, edgeGrad.y, 0.0));
    else nb = normalize(n + vec3(0.0, edgeGrad.y, edgeGrad.x));

    float cornerAO = smoothstep(0.0, 0.70, 5.2 - abs(p.x)) * smoothstep(0.0, 0.70, 6.2 - p.z) * smoothstep(0.0, 0.60, p.y + 1.65);
    float ao = 0.42 + 0.58 * clamp(cornerAO + 0.22, 0.0, 1.0);
    vec3 col = albedo * vec3(0.09, 0.20, 0.28) * ao;

    float caust = waterCaustic(p.xz + p.y * 0.22, t, s.downwash);
    vec3 l1 = vec3(-1.1, -0.82, 6.12) - p;
    vec3 l2 = vec3( 2.7, -0.82, 6.12) - p;
    float aL1 = 1.0 / (1.0 + 0.45 * dot(l1, l1));
    float aL2 = 1.0 / (1.0 + 0.45 * dot(l2, l2));
    col += albedo * POOL_CYAN * (aL1 + aL2) * (1.2 + 1.6 * caust);

    vec3 redL = evalRedNeonLight(p, nb, t);
    float neonCaust = submerged ? (0.55 + 2.25 * caust) : 1.0;
    col += albedo * redL * neonCaust * 1.95;
    vec3 Lneon = normalize(vec3(-6.25, 2.35, clamp(p.z, -0.5, 5.5)) - p);
    col += RED_NEON * pow(max(dot(nb, normalize(Lneon + V)), 0.0), 40.0) * grout * 0.48 * (0.5 + caust);

    vec3 Ls; float atten;
    float spot = evalSearchlightSpot(p, s, Ls, atten);
    if (spot > 0.001) {
        float ndl = max(dot(nb, Ls), 0.0);
        float beamCaust = submerged ? (0.62 + 4.4 * waterCaustic(p.xz * 1.32 + Ls.xz * p.y * 0.55, t * 1.35, s.downwash)) : 1.0;
        col += albedo * XENON * (spot * atten * ndl * 17.5 * beamCaust);
        col += XENON * pow(max(dot(nb, normalize(Ls + V)), 0.0), 68.0) * spot * atten * grout * 2.8 * beamCaust;
    }

    return col;
}

// ---------------- Photographic Midnight Skyline (Wren's sky_pano.jpg + Seamless 360 Fallback) ----------------
vec3 shadeNightSkyAndCity(vec3 rd, ShotState s, float t) {
    if (uHasSkyTex > 0.5) {
        // Seamless 360° mirrored wrap of Wren's photographic midnight skyline panorama (zero edge streaks!)
        float az = atan(rd.x, rd.z); // -PI..PI, 0 is straight ahead (+Z)
        float uRaw = az / 1.95 + 0.5;
        float uUse = 1.0 - abs(fract(uRaw * 0.5) * 2.0 - 1.0);
        uUse = clamp(uUse, 0.005, 0.995);
        float v = clamp(0.74 - rd.y * 1.42, 0.01, 0.98);
        vec3 tex = texture(uSkyTex, vec2(uUse, v)).rgb;
        // Convert sRGB -> linear & match low-key midnight HDR headroom
        vec3 lin = pow(max(tex, vec3(0.0)), vec3(2.2)) * 1.15;
        // Subtle red neon atmospheric bleed on far left
        float leftGlow = smoothstep(0.08, -0.82, rd.x) * smoothstep(0.58, -0.05, rd.y);
        lin += RED_NEON * 0.055 * leftGlow;
        // Darken smoothly high toward zenith
        lin = mix(lin, vec3(0.003, 0.006, 0.014), smoothstep(0.42, 0.85, rd.y));
        return lin;
    }

    // Procedural fallback if sky texture isn't loaded yet
    float h = clamp(rd.y, 0.0, 1.0);
    vec3 horizonCol = vec3(0.015, 0.024, 0.046);
    vec3 zenithCol  = vec3(0.002, 0.005, 0.011);
    vec3 sky = mix(horizonCol, zenithCol, pow(h, 0.52));
    float leftGlow = smoothstep(0.08, -0.82, rd.x) * smoothstep(0.58, -0.05, rd.y);
    sky += RED_NEON * 0.088 * leftGlow;
    return sky;
}

// ---------------- Helicopter Shading (Neon 3D Airframe + Wren Photographic Riveted Skin!) ----------------
vec3 shadeHelicopter(vec3 p, vec3 n, vec3 rd, float matId, ShotState s, float t) {
    vec3 V = -rd;
    vec3 col = vec3(0.0);

    vec3 lp = p - s.heliPos;
    lp.xz = rot2(s.heliYaw) * lp.xz;
    lp.yz = rot2(s.heliPitch) * lp.yz;
    lp.xy = rot2(s.heliRoll) * lp.xy;

    if (matId > 12.5 && matId < 13.5) {
        float facing = pow(max(dot(n, V), 0.0), 0.5);
        return vec3(15.0, 18.5, 23.0) * (0.3 + 0.7 * facing) * (0.15 + 0.85 * s.searchPower);
    }
    if (matId > 13.5 && matId < 14.5) {
        float isStrobe = step(-0.2, lp.z);
        float intensity = mix(4.2, 1.4 + 17.0 * s.strobe, isStrobe);
        return vec3(1.0, 0.05, 0.03) * intensity;
    }
    if (matId > 14.5) {
        return vec3(0.06, 1.0, 0.24) * 4.8;
    }

    float fresnel = pow(1.0 - max(dot(n, V), 0.0), 3.6);

    if (matId > 10.5 && matId < 11.5) {
        vec3 reflDir = reflect(rd, n);
        vec3 envRefl = shadeNightSkyAndCity(reflDir, s, t);

        float headL = smoothstep(0.19, 0.11, length(lp.xy - vec2(-0.34, 0.24)));
        float shldL = smoothstep(0.30, 0.16, length((lp.xy - vec2(-0.34, -0.02)) * vec2(0.75, 1.2)));
        float headR = smoothstep(0.19, 0.11, length(lp.xy - vec2( 0.34, 0.24)));
        float shldR = smoothstep(0.30, 0.16, length((lp.xy - vec2( 0.34, -0.02)) * vec2(0.75, 1.2)));
        float pilots = clamp(headL + shldL + headR + shldR, 0.0, 1.0);

        float visorGlint = smoothstep(0.08, 0.02, length(lp.xy - vec2(-0.34, 0.25)))
                         + smoothstep(0.08, 0.02, length(lp.xy - vec2( 0.34, 0.25)));

        float dashGlow = smoothstep(0.50, -0.08, lp.y) * smoothstep(0.88, 0.10, abs(lp.x)) * step(lp.z, -0.55);
        vec3 avionics = mix(vec3(0.04, 0.42, 0.30), vec3(0.38, 0.22, 0.04), smoothstep(-0.2, 0.3, lp.x)) * dashGlow * 1.25;
        vec3 interior = avionics * (1.0 - 0.92 * pilots) + vec3(0.01, 0.015, 0.022) * pilots + vec3(0.05, 0.22, 0.16) * visorGlint * 0.45;

        vec3 Ln = normalize(vec3(-6.25, 2.35, 3.0) - p);
        float redSpec = pow(max(dot(n, normalize(Ln + V)), 0.0), 52.0);
        vec3 poolBounce = vec3(0.15, 0.24, 0.38) * s.searchPower * smoothstep(0.1, -0.7, n.y);
        col = interior * (1.0 - fresnel * 0.72)
            + (envRefl * 1.6 + poolBounce) * (0.16 + 0.84 * fresnel)
            + RED_NEON * (redSpec * 2.2 + 0.28 * fresnel * smoothstep(0.2, -0.8, n.x));
        return col;
    }

    // Triplanar sample of Wren's photographic riveted/brushed aircraft skin onto our 3D airframe!
    float metalGrain = 0.5;
    if (uHasMetalTex > 0.5) {
        vec3 an = abs(n);
        vec3 bw = an / max(an.x + an.y + an.z, 0.001);
        float mXY = texture(uMetalTex, fract(lp.xy * 0.65)).r;
        float mZY = texture(uMetalTex, fract(lp.zy * 0.65)).r;
        float mXZ = texture(uMetalTex, fract(lp.xz * 0.65)).r;
        metalGrain = mXY * bw.z + mZY * bw.x + mXZ * bw.y;
    }

    float isMetal = step(11.5, matId);
    vec3 albedo = mix(vec3(0.015, 0.020, 0.028), vec3(0.058, 0.068, 0.082), isMetal);
    albedo *= mix(0.68, 1.38, metalGrain);
    float panelZ = smoothstep(0.016, 0.0, abs(fract(lp.z * 1.35) - 0.5) - 0.486);
    float panelY = smoothstep(0.014, 0.0, abs(fract(lp.y * 2.10) - 0.5) - 0.488);
    albedo *= (1.0 - 0.35 * max(panelZ, panelY));

    // Environment reflection off rain-wet painted fuselage
    vec3 envRefl = shadeNightSkyAndCity(reflect(rd, n), s, t);
    col += envRefl * (0.08 + 0.32 * fresnel) * (0.65 + 0.7 * metalGrain);

    float exhaustGlow = smoothstep(0.45, 0.10, length(lp - vec3(0.0, 0.80, 1.85))) * step(1.4, lp.z);
    col += vec3(0.85, 0.25, 0.05) * exhaustGlow * 0.25;

    vec3 neonL = evalRedNeonLight(p, n, t);
    vec3 Lneon = normalize(vec3(-6.25, 2.35, 3.5) - p);
    float specN = pow(max(dot(n, normalize(Lneon + V)), 0.0), mix(34.0, 68.0, isMetal));
    col += albedo * neonL * 2.5 + RED_NEON * specN * (0.65 + 0.95 * fresnel) * (0.7 + 0.6 * metalGrain);

    vec3 Lbounce = normalize(vec3(0.0, -0.5, 4.5) - p);
    float ndb = max(dot(n, Lbounce), 0.0);
    float specB = pow(max(dot(n, normalize(Lbounce + V)), 0.0), mix(28.0, 62.0, isMetal));
    vec3 xenonBounce = vec3(0.56, 0.74, 0.98) * s.searchPower;
    col += albedo * xenonBounce * ndb * 2.4 + xenonBounce * specB * (0.42 + 0.65 * isMetal);

    vec3 Lmoon = normalize(vec3(0.38, 0.86, -0.22));
    float ndm = max(dot(n, Lmoon), 0.0);
    col += albedo * vec3(0.22, 0.32, 0.50) * (0.28 + 0.72 * ndm);
    col += vec3(0.20, 0.30, 0.48) * fresnel * (0.48 + 0.72 * max(n.y, 0.0));

    float dStrobe = length(lp - vec3(0.0, 1.74, 6.82));
    col += vec3(1.0, 0.07, 0.04) * (s.strobe * 2.8 / (1.0 + dStrobe * dStrobe * 0.42)) * (albedo * 4.5 + 0.09);

    return col;
}

vec4 evalSpinningRotor(vec3 ro, vec3 rd, ShotState s, float t, float maxT) {
    vec3 lro = ro - s.heliPos;
    lro.xz = rot2(s.heliYaw) * lro.xz;
    lro.yz = rot2(s.heliPitch) * lro.yz;
    lro.xy = rot2(s.heliRoll) * lro.xy;

    vec3 lrd = rd;
    lrd.xz = rot2(s.heliYaw) * lrd.xz;
    lrd.yz = rot2(s.heliPitch) * lrd.yz;
    lrd.xy = rot2(s.heliRoll) * lrd.xy;

    if (abs(lrd.y) < 1e-4) return vec4(0.0);
    float tr = (1.76 - lro.y) / lrd.y;
    if (tr <= 0.1 || tr >= maxT) return vec4(0.0);

    vec3 hp = lro + lrd * tr;
    vec2 rp = hp.xz - vec2(0.0, -0.05);
    float r = length(rp);
    if (r < 0.34 || r > 5.55) return vec4(0.0);

    float ang = atan(rp.y, rp.x) + s.rotorAngle;
    float sector = mod(ang + PI * 0.25, PI * 0.5) - PI * 0.25;
    float leadEdge = smoothstep(0.08, -0.02, sector) * smoothstep(-0.56, -0.04, sector);
    float coreSweep = pow(abs(cos(ang * 2.0)), 6.0);
    float tipMark = smoothstep(5.16, 5.28, r) * smoothstep(5.50, 5.38, r);
    float alpha = (0.04 + 0.34 * leadEdge + 0.24 * coreSweep + 0.05 * tipMark) * smoothstep(5.55, 5.15, r) * smoothstep(0.34, 0.54, r);

    vec3 rCol = vec3(0.015, 0.020, 0.032);
    float leftMask = smoothstep(1.2, -3.8, rp.x);
    rCol += RED_NEON * (0.68 * leftMask * (0.5 * leadEdge + 0.5 * coreSweep) + 0.45 * tipMark * leftMask);
    rCol += vec3(0.45, 0.62, 0.85) * s.searchPower * (0.25 * (leadEdge + coreSweep) + 0.65 * tipMark) * smoothstep(0.8, -3.0, rp.y);
    return vec4(rCol, clamp(alpha, 0.0, 0.72));
}

vec3 evalVolumetrics(vec3 ro, vec3 rd, float maxT, ShotState s, float t, bool underwater) {
    vec3 acc = vec3(0.0);
    float capT = min(maxT, underwater ? 10.0 : 20.0);
    if (capT <= 0.15) return acc;

    int steps = (uQuality >= 2) ? (underwater ? 22 : 24) : (underwater ? 12 : 12);
    float dt = capT / float(steps);
    float jitter = hash12(gl_FragCoord.xy + vec2(float(uFrame) * 13.7, float(uFrame) * 29.3));
    float rayT = (0.2 + 0.8 * jitter) * dt;

    float phase = pow(max(dot(rd, -s.searchDir), 0.0), 6.0) * 0.75 + 0.22;

    for (int i = 0; i < 24; ++i) {
        if (i >= steps) break;
        vec3 p = ro + rd * rayT;
        vec3 Ldir; float atten;
        float spot = evalSearchlightSpot(p, s, Ldir, atten);

        if (spot > 0.004) {
            if (underwater && p.y < 0.01) {
                float caust = 0.45 + 1.90 * waterCaustic(p.xz * 1.0 + Ldir.xz * p.y * 0.4, t * 1.2, s.downwash);
                float depthFade = exp(p.y * 1.2);
                float waterAtten = exp(-rayT * 0.28);
                float nearCut = smoothstep(0.35, 1.4, rayT);
                acc += XENON * spot * atten * caust * depthFade * waterAtten * nearCut * 0.095 * dt;
            } else if (!underwater && p.y > -0.10) {
                float sprayHeight = exp(-max(p.y, 0.0) * 0.48);
                float mist = 0.60 + 0.65 * fbm2(p.xz * 0.44 + vec2(0.0, t * 3.0) + p.y * 0.45);
                float density = (0.036 + 0.095 * s.downwash * sprayHeight) * mist;
                float eyeFade = smoothstep(0.8, 3.0, rayT);
                acc += XENON * spot * atten * density * phase * eyeFade * 0.25 * dt;
            }
        }
        rayT += dt;
    }

    if (!underwater && s.downwash > 0.05) {
        for (int layer = 0; layer < 2; ++layer) {
            float d = (layer == 0) ? 4.2 : 7.8;
            if (d >= maxT) continue;
            vec3 p = ro + rd * d;
            if (p.y < -0.05) continue;
            vec2 sp = vec2(p.x * 1.0 + p.y * 0.35, p.y * 0.22 + t * (4.8 + float(layer) * 2.2));
            vec2 g = sp * (layer == 0 ? 5.2 : 8.5);
            vec2 id = floor(g);
            vec2 f = fract(g) - 0.5;
            float r1 = hash12(id + float(layer) * 71.3);
            if (r1 > 0.78) {
                float xOff = (hash12(id + 11.7) - 0.5) * 0.55;
                float streak = smoothstep(0.055, 0.0, abs(f.x - xOff)) * smoothstep(0.42, 0.0, abs(f.y));
                vec3 Ls; float atten;
                float spot = evalSearchlightSpot(p, s, Ls, atten);
                float leftRed = smoothstep(1.0, -4.5, p.x);
                vec3 sCol = XENON * (spot * atten * 6.5 + 0.04) + RED_NEON * leftRed * 0.45;
                acc += sCol * streak * s.downwash * exp(-max(p.y, 0.0) * 0.35) * 0.55;
            }
        }
    }

    return acc;
}

vec3 traceAboveWater(vec3 ro, vec3 rd, ShotState s, float t, out float hitDist) {
    HitInfo arch = tracePoolAndRoof(ro, rd, false);
    float bestT = arch.t;
    int bestMat = arch.mat;
    vec3 bestPos = arch.pos;
    vec3 bestNrm = arch.nrm;

    vec3 oc = ro - (s.heliPos + vec3(0.0, 0.15, 1.6));
    float b = dot(oc, rd);
    float c = dot(oc, oc) - 7.6 * 7.6;
    float disc = b * b - c;
    float heliMat = 0.0;
    if (disc > 0.0) {
        float sd = sqrt(disc);
        float tMin = max(0.05, -b - sd);
        float tMax = min(bestT, -b + sd);
        if (tMin < tMax) {
            float tm = tMin;
            int hSteps = (uQuality >= 2) ? 72 : 42;
            for (int i = 0; i < 72; ++i) {
                if (i >= hSteps) break;
                vec3 p = ro + rd * tm;
                vec2 d = sdHelicopter(p, s);
                if (d.x < 0.007) {
                    bestT = tm;
                    bestPos = p;
                    bestNrm = calcHeliNormal(p, s);
                    bestMat = 20;
                    heliMat = d.y;
                    break;
                }
                tm += max(d.x * 0.84, 0.014);
                if (tm > tMax) break;
            }
        }
    }

    hitDist = bestT;
    vec3 col;

    if (bestMat == 0) {
        col = shadeNightSkyAndCity(rd, s, t);
    } else if (bestMat == 20) {
        col = shadeHelicopter(bestPos, bestNrm, rd, heliMat, s, t);
    } else if (bestMat == 5) {
        float flicker = 0.97 + 0.03 * sin(t * 25.0) * sin(t * 6.7);
        col = vec3(8.5, 0.22, 0.14) * flicker;
    } else if (bestMat == 6) {
        col = shadeChromeLadder(bestPos, bestNrm, -rd, s, t, false);
    } else if (bestMat == 1) {
        col = shadePoolTile(bestPos, bestNrm, -rd, s, t, false);
    } else {
        vec3 base = (bestMat == 2) ? vec3(0.018, 0.022, 0.028) : vec3(0.025, 0.029, 0.037);
        float grain = fbm2(bestPos.xz * 3.8 + bestPos.y * 2.2);
        base *= (0.72 + 0.48 * grain);
        vec3 V = -rd;
        float fres = pow(1.0 - max(dot(bestNrm, V), 0.0), 4.0);
        col = base * vec3(0.08, 0.12, 0.18);
        vec3 neonL = evalRedNeonLight(bestPos, bestNrm, t);
        col += base * neonL * 2.6;
        vec3 Ln = normalize(vec3(-6.25, 2.35, clamp(bestPos.z, -0.5, 5.5)) - bestPos);
        col += RED_NEON * pow(max(dot(bestNrm, normalize(Ln + V)), 0.0), 42.0) * (0.30 + 0.85 * fres);
        vec3 Ls; float atten;
        float spot = evalSearchlightSpot(bestPos, s, Ls, atten);
        col += base * XENON * spot * atten * max(dot(bestNrm, Ls), 0.0) * 10.5;
        col += XENON * pow(max(dot(bestNrm, normalize(Ls + V)), 0.0), 56.0) * spot * atten * 2.2;
    }

    vec4 rotor = evalSpinningRotor(ro, rd, s, t, bestT);
    col = mix(col, rotor.rgb, rotor.a);

    vec3 toLens = s.searchOrigin - ro;
    float proj = dot(toLens, rd);
    if (proj > 0.0 && proj < bestT + 0.35) {
        vec3 closest = ro + rd * proj;
        float perp = length(closest - s.searchOrigin);
        float aimAtUs = pow(max(dot(normalize(ro - s.searchOrigin), s.searchDir), 0.0), 8.0);
        float tightCore = exp(-perp * 10.5) * (1.8 + 4.4 * aimAtUs);
        float softHalo  = exp(-perp * 3.4) * (0.09 + 0.24 * aimAtUs);
        col += vec3(0.86, 0.94, 1.0) * (tightCore + softHalo) * s.searchPower;
    }

    return col;
}

bool intersectWater(vec3 ro, vec3 rd, float t, float downwash, out float tHit, out vec3 pos, out vec3 nrm) {
    if (abs(rd.y) < 1e-4) return false;
    float tPlane = -ro.y / rd.y;
    if (tPlane < 0.01) return false;

    float tc = tPlane;
    int wSteps = (uQuality >= 2) ? 4 : 3;
    for (int i = 0; i < 4; ++i) {
        if (i >= wSteps) break;
        vec3 p = ro + rd * tc;
        float h = waterHeight(p.xz, t, downwash);
        float diff = h - p.y;
        tc += diff / rd.y * 0.72;
        if (abs(diff) < 0.002) break;
    }
    if (tc < 0.01) return false;
    pos = ro + rd * tc;
    if (pos.x < -5.22 || pos.x > 5.22 || pos.z < -4.52 || pos.z > 6.24) return false;
    tHit = tc;
    nrm = waterNormal(pos.xz, t, downwash);
    return true;
}

vec3 applyUnderwaterBubbles(vec3 baseCol, vec3 ro, vec3 rd, float maxT, ShotState s, float t) {
    vec3 col = baseCol;
    for (int i = 0; i < 3; ++i) {
        float depth = (i == 0) ? 1.15 : ((i == 1) ? 2.25 : 3.6);
        if (depth >= maxT) continue;
        vec3 p = ro + rd * depth;
        if (p.y > -0.03) continue;
        float scale = (i == 0) ? 5.8 : ((i == 1) ? 8.8 : 13.0);
        vec2 g = p.xy * scale - vec2(sin(t * 1.1 + p.y * 3.0 + float(i)) * 0.22, t * (0.48 + 0.85 * s.downwash));
        vec2 id = floor(g);
        vec2 f = fract(g) - 0.5;
        float r1 = hash12(id + float(i) * 41.3);
        if (r1 > 0.80) {
            vec2 off = (vec2(hash12(id + 3.1), hash12(id + 9.7)) - 0.5) * 0.52;
            vec2 d = f - off;
            float dist = length(d);
            float rad = mix(0.025, 0.068, hash12(id + 17.3));
            if (dist < rad) {
                float nr = dist / rad;
                float rim = pow(nr, 2.8);
                float spec = smoothstep(0.38, 0.05, length(d / rad - vec2(-0.28, 0.34)));
                vec3 Ls; float atten;
                float spot = evalSearchlightSpot(p, s, Ls, atten);
                vec3 rimCol = RED_NEON * 0.38 + POOL_CYAN * 0.16 + XENON * (0.22 + spot * atten * 3.8);
                col = mix(col * 0.55, rimCol, rim * 0.72) + (vec3(0.95, 0.98, 1.0) + RED_NEON * 0.35) * spec * 0.65;
            }
        }
    }
    return col;
}

void main() {
    float t = uTime;
    ShotState s = getShotState(t);

    vec2 px = gl_FragCoord.xy + uJitter;
    vec2 ndc = (px / uRes) * 2.0 - 1.0;
    ndc.x *= uRes.x / uRes.y;

    vec3 fwd;
    if (uInteractive > 0.5) {
        // Free 360-degree user look in "Enter the Scene"!
        float cy = cos(uUserYaw), sy = sin(uUserYaw);
        float cp = cos(uUserPitch), sp = sin(uUserPitch);
        fwd = normalize(vec3(sy * cp, sp, cy * cp));
    } else {
        fwd = normalize(s.camTarget - s.camPos);
    }
    vec3 right = normalize(cross(vec3(0.0, 1.0, 0.0), fwd));
    vec3 up    = cross(fwd, right);

    float roll = sin(t * 1.45) * 0.014 * smoothstep(4.5, 6.2, t) * (1.0 - uInteractive);
    vec2 rNDC = rot2(roll) * ndc;
    float focal = 1.65;
    vec3 rd = normalize(fwd * focal + right * rNDC.x + up * rNDC.y);

    vec3 lensSamplePt = s.camPos + rd * 0.095;
    float surfAtLens = waterHeight(lensSamplePt.xz, t, s.downwash);
    float signedH = lensSamplePt.y - surfAtLens;
    bool pixelUnderwater = (signedH < 0.0);

    vec3 col = vec3(0.0);
    vec3 waterExtinct = vec3(0.42, 0.16, 0.11);

    if (pixelUnderwater) {
        HitInfo poolHit = tracePoolAndRoof(s.camPos, rd, true);
        float tSurf = 1e5;
        vec3 surfPos, surfNrm;
        bool hitSurf = intersectWater(s.camPos, rd, t, s.downwash, tSurf, surfPos, surfNrm);

        if (hitSurf && tSurf < poolHit.t) {
            vec3 N = -surfNrm;
            float cosI = clamp(dot(-rd, N), 0.0, 1.0);
            vec3 refrDir = refract(rd, N, 1.333);
            vec3 reflDir = reflect(rd, N);

            HitInfo tirHit = tracePoolAndRoof(surfPos + reflDir * 0.01, reflDir, true);
            vec3 tirCol = vec3(0.005, 0.014, 0.024);
            if (tirHit.mat == 1) {
                tirCol = shadePoolTile(tirHit.pos, tirHit.nrm, -reflDir, s, t, true);
                tirCol *= exp(-tirHit.t * waterExtinct * 0.65);
            } else if (tirHit.mat == 6) {
                tirCol = shadeChromeLadder(tirHit.pos, tirHit.nrm, -reflDir, s, t, true);
                tirCol *= exp(-tirHit.t * waterExtinct * 0.65);
            } else if (tirHit.mat == 5) {
                tirCol = vec3(7.5, 0.18, 0.12);
            }

            vec3 Lstrip = normalize(vec3(surfPos.x, 0.03, 6.20) - surfPos);
            float stripRib = pow(max(dot(surfNrm, normalize(Lstrip + vec3(0.0, 0.45, -0.55))), 0.0), 12.0);
            vec3 LneonSurf = normalize(vec3(-6.25, 2.35, clamp(surfPos.z, -0.5, 5.5)) - surfPos);
            float neonRib = pow(max(dot(surfNrm, normalize(LneonSurf + vec3(0.0, 0.55, -0.45))), 0.0), 14.0);
            float leftGrad = smoothstep(4.8, -4.5, surfPos.x);
            tirCol += RED_NEON * (stripRib * 2.8 + neonRib * 3.2 * (0.28 + 0.72 * leftGrad));

            if (length(refrDir) < 0.001) {
                col = tirCol;
            } else {
                float fres = 0.02 + 0.98 * pow(1.0 - cosI, 4.0);
                float aboveDist;
                vec3 aboveCol = traceAboveWater(surfPos + vec3(0.0, 0.02, 0.0), refrDir, s, t, aboveDist);
                vec3 Ls; float atten;
                float spot = evalSearchlightSpot(surfPos, s, Ls, atten);
                aboveCol += XENON * spot * atten * 3.2;
                aboveCol += RED_NEON * (stripRib * 2.2 + neonRib * 2.4 * (0.35 + 0.65 * leftGrad));
                col = mix(aboveCol, tirCol, clamp(fres, 0.0, 1.0));
            }
            col *= exp(-tSurf * waterExtinct * 0.85);
            col += vec3(0.004, 0.012, 0.020) * (1.0 - exp(-tSurf * 0.30));
            col += evalVolumetrics(s.camPos, rd, tSurf, s, t, true);
            col = applyUnderwaterBubbles(col, s.camPos, rd, tSurf, s, t);
        } else {
            vec3 hitCol;
            if (poolHit.mat == 6) hitCol = shadeChromeLadder(poolHit.pos, poolHit.nrm, -rd, s, t, true);
            else if (poolHit.mat == 5) hitCol = vec3(8.5, 0.22, 0.14);
            else hitCol = shadePoolTile(poolHit.pos, poolHit.nrm, -rd, s, t, true);

            float d = min(poolHit.t, 16.0);
            vec3 fogCol = vec3(0.005, 0.014, 0.024) + RED_NEON * 0.012;
            col = mix(fogCol, hitCol, exp(-d * waterExtinct * 0.85));
            col += evalVolumetrics(s.camPos, rd, d, s, t, true);
            col = applyUnderwaterBubbles(col, s.camPos, rd, d, s, t);
        }
    } else {
        float aboveDist;
        vec3 aboveCol = traceAboveWater(s.camPos, rd, s, t, aboveDist);

        float tSurf = 1e5;
        vec3 surfPos, surfNrm;
        bool hitSurf = intersectWater(s.camPos, rd, t, s.downwash, tSurf, surfPos, surfNrm);

        if (hitSurf && tSurf < aboveDist) {
            vec3 V = -rd;
            float cosI = clamp(dot(V, surfNrm), 0.0, 1.0);
            float fres = 0.06 + 0.94 * pow(1.0 - cosI, 4.2);

            vec3 reflDir = reflect(rd, surfNrm);
            reflDir.y = max(reflDir.y, 0.012);
            float reflDist;
            vec3 reflCol = traceAboveWater(surfPos + vec3(0.0, 0.03, 0.0), reflDir, s, t, reflDist);

            vec3 refrDir = refract(rd, surfNrm, 1.0 / 1.333);
            HitInfo subHit = tracePoolAndRoof(surfPos + refrDir * 0.02, refrDir, true);
            vec3 subCol = vec3(0.003, 0.009, 0.016);
            if (subHit.mat == 1) {
                subCol = shadePoolTile(subHit.pos, subHit.nrm, -refrDir, s, t, true);
                subCol *= exp(-subHit.t * waterExtinct * 1.95);
            } else if (subHit.mat == 6) {
                subCol = shadeChromeLadder(subHit.pos, subHit.nrm, -refrDir, s, t, true);
                subCol *= exp(-subHit.t * waterExtinct * 1.5);
            }

            col = mix(subCol, reflCol, fres);

            vec3 Lstrip = normalize(vec3(surfPos.x, 0.04, 6.20) - surfPos);
            float stripSpec = pow(max(dot(surfNrm, normalize(Lstrip + V)), 0.0), 30.0);
            vec3 Lneon = normalize(vec3(-6.25, 2.35, clamp(surfPos.z, -0.5, 5.5)) - surfPos);
            float redSpec = pow(max(dot(surfNrm, normalize(Lneon + V)), 0.0), 42.0);
            col += RED_NEON * (stripSpec * 3.8 + redSpec * 4.8 * smoothstep(3.8, -4.5, surfPos.x));

            vec3 Ls; float atten;
            float spot = evalSearchlightSpot(surfPos, s, Ls, atten);
            col += XENON * pow(max(dot(surfNrm, normalize(Ls + V)), 0.0), 100.0) * spot * atten * 26.0;
            float crest = smoothstep(0.014, 0.036, surfPos.y) * smoothstep(1.8, 6.2, surfPos.z) * s.downwash;
            col += (vec3(0.32, 0.44, 0.58) * (0.22 + spot * 2.5) + RED_NEON * 0.35) * crest;

            col += evalVolumetrics(s.camPos, rd, tSurf, s, t, false);
        } else {
            col = aboveCol;
            col += evalVolumetrics(s.camPos, rd, aboveDist, s, t, false);
        }
    }

    float meniscus = exp(-abs(signedH) * 145.0) * smoothstep(0.16, 0.0, abs(s.camPos.y));
    if (meniscus > 0.01) {
        vec3 rimCol = mix(vec3(0.10, 0.28, 0.38), XENON * s.searchPower * 0.55 + RED_NEON * 0.65, 0.62);
        col = mix(col * 0.35, rimCol * 0.95, meniscus * 0.72);
    }

    fragColor = vec4(max(col, vec3(0.0)) * uWeight, 1.0);
}
