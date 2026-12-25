enum WidgetInkShaders {
    static let source =
        common + fluidSource + emberSource + matrixSource + barSource + waveShared + waveSource + ribbonSource

    static let ribbonVertexFunction = "ribbonVertex"
    static let ribbonFragmentFunction = "ribbonFragment"

    private static let common = """
        #include <metal_stdlib>
        using namespace metal;

        struct Uniforms {
            float4 viewport;
            float4 motion;
            float4 tint;
            float4 detail;
            float4 deep;
            float4 body;
            float4 pale;
            float4 shadow;
        };

        struct CanvasVertex {
            float4 position [[position]];
        };

        static float bell(float x) { return exp(-x * x); }
        static float lamp(float x) { return 0.5 + 0.5 * cos(x); }
        static float span(float at, float from, float to) { return saturate((at - from) / (to - from)); }
        static float4 over(float4 top, float4 bottom) { return top + bottom * (1.0 - top.a); }
        static float4 ink(float3 color, float alpha) { return float4(color * alpha, alpha); }

        static float3 pigment(float t, constant Uniforms &u) {
            t = saturate(t);
            return t < 0.5
                ? mix(u.deep.rgb, u.body.rgb, smoothstep(0.0, 0.5, t))
                : mix(u.body.rgb, u.pale.rgb, smoothstep(0.5, 1.0, t));
        }

        static float3 cut(float t, constant Uniforms &u) {
            float w = max(fwidth(t) * 0.75, 0.004);
            float3 c = mix(u.deep.rgb, mix(u.deep.rgb, u.body.rgb, 0.58), smoothstep(0.17 - w, 0.17 + w, t));
            c = mix(c, u.body.rgb, smoothstep(0.4 - w, 0.4 + w, t));
            c = mix(c, mix(u.body.rgb, u.pale.rgb, 0.55), smoothstep(0.66 - w, 0.66 + w, t));
            return mix(c, u.pale.rgb, smoothstep(0.84 - w, 0.84 + w, t));
        }

        static float4 place(float2 point, float4 viewport) {
            return float4(point * float2(2.0, -2.0) * viewport.z / viewport.xy, 0.0, 1.0);
        }

        vertex CanvasVertex canvasVertex(uint id [[vertex_id]]) {
            return {float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0.0, 1.0)};
        }

        """

    private static let fluidSource = """
        static float2 waveSlope(float2 q, float t, float energy, constant float4 *bands) {
            float4 x = bands[0], y = bands[1], drift = bands[2], lift = bands[3];
            float2 stream = float2(0.52 * t + 0.3 * x.x, -0.37 * t + 0.33 * y.x);
            float2 warp = float2(2.6 * q.y, 3.2 * q.x) + stream + float2(1.7, -0.5);
            float2 u = q + float2(0.21, 0.22) * sin(warp);
            float4 kx = float4(3.1, -2.8, 5.5, 9.3);
            float4 ky = float4(3.7, 4.7, 2.1, -7.2);
            float4 theta = kx * u.x + ky * u.y + float4(0.7, -1.2, 0.9, -1.6) * t
                + float4(2.6, -0.8, 0.7, 1.3) + 0.56 * x + 0.71 * lift;
            float4 weight = float4(0.071, 0.046, 0.029, 0.009) * (1.0 + 0.23 * energy);
            float4 wave = weight * cos(theta + 0.52 * y - 0.61 * drift);
            float2 du = float2(dot(wave, kx), dot(wave, ky));
            return du + du.yx * float2(0.704, 0.546) * cos(warp.yx);
        }

        static float folds(float3 r, float blur) {
            float e = -0.92 * r.y - 0.39 * r.x + 0.12;
            float bounce = smoothstep(0.0, 1.0, -e);
            float under = 0.03 + 0.4 * bounce * bounce;
            float above = 0.5 + 0.34 * exp(-2.6 * max(e, 0.0));
            float key = dot(r, normalize(float3(-0.49, -0.74, 0.48)));
            return mix(under, above, smoothstep(-blur, blur, e)) + 0.3 * smoothstep(0.4, 1.0, key);
        }

        static float2 outline(float2 p, constant Uniforms &u, constant float4 *bands) {
            float radial = length(p);
            float2 dir = p / max(radial, 0.0001);
            float2 tangent = float2(-dir.y, dir.x);
            float2 m2 = float2(dot(dir, float2(dir.x, -dir.y)), 2.0 * dir.x * dir.y);
            float2 m3 = dir * m2.x + tangent * m2.y;
            float2 m4 = dir * m3.x + tangent * m3.y;
            float2 m5 = dir * m4.x + tangent * m4.y;
            float4 a = float4(m2.x, m3.x, m4.x, m5.x);
            float4 b = float4(m2.y, m3.y, m4.y, m5.y);
            float4 x = bands[0], y = bands[1];
            float slope = dot(a * y - b * x, float4(2.0, 3.0, 4.0, 5.0));
            float base = 12.35 + 5.3 * u.motion.y;
            float radius = base + dot(a * x + b * y, float4(1.0));
            float shudder = u.detail.x, age = u.detail.y;
            if (shudder > 0.0) {
                float lobe = 9.0 * atan2(p.y, p.x + 0.000001) + 40.0 * age;
                radius += shudder * base * (0.05 * sin(lobe) - 0.02 * (1.0 + sin(6.0 * age)));
                slope += shudder * base * 0.45 * cos(lobe);
            }
            return float2(radius, slope);
        }

        static float4 fluidShadow(float2 p, float radial, constant Uniforms &u, constant float4 *bands) {
            float capsuleFade = 1.0 - smoothstep(18.8, 20.0, radial);
            if (capsuleFade <= 0.0) return float4(0.0);
            float2 q = p - float2(0.0, 1.5);
            float fall = length(q) - outline(q, u, bands).x;
            float strength = mix(0.3, 0.44, u.shadow.w);
            float shade = strength * (1.0 - smoothstep(-1.6, 2.4, fall)) * capsuleFade;
            return float4(u.shadow.rgb * shade, shade);
        }

        static float4 satinDrop(float2 p, float aa, float4 ground, constant Uniforms &u, constant float4 *bands) {
            float2 rim = outline(p, u, bands);
            float radial = length(p), radius = rim.x, slope = rim.y;
            float d = radial - radius;
            if (d >= aa) return ground;
            float base = 12.35 + 5.3 * u.motion.y;
            float2 dir = p / max(radial, 0.0001);
            float2 tangent = float2(-dir.y, dir.x);
            float coverage = 1.0 - smoothstep(-aa, aa, d);
            float s = min(radial / radius, 1.0);
            float z = sqrt(max(0.0, 1.0 - s * s));
            float2 normalXY = dir * s - tangent * (s * s * s * slope / radius);
            float2 grad = waveSlope(p / base, u.motion.x, u.motion.y, bands);
            float3 n = normalize(float3(normalXY * (0.62 + 0.38 * s * s) - grad * z * z, z));
            float3 ray = 2.0 * n.z * n - float3(0.0, 0.0, 1.0);
            float edge = pow(max(0.0, 1.0 - n.z), 3.0);
            float3 c = pigment(folds(ray, 0.17) + 0.03 + 0.08 * u.shadow.w - 0.26 * edge, u);
            return float4(c * coverage, coverage) + ground * (1.0 - coverage);
        }

        fragment float4 fluidFragment(
            CanvasVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]], constant float4 *bands [[buffer(1)]]
        ) {
            float2 p = (in.position.xy - u.viewport.xy * 0.5) / u.viewport.z;
            float radial = length(p);
            if (radial >= 20.5) return float4(0.0);
            float aa = 0.64 / u.viewport.z;
            float2 centerRim = outline(p, u, bands);
            float centerD = radial - centerRim.x;
            float4 ground = centerD > -2.0 * aa ? fluidShadow(p, radial, u, bands) : float4(0.0);
            if (centerD >= 2.0 * aa) return ground;
            if (aa < 0.12) return satinDrop(p, aa, ground, u, bands);
            float2 offset = float2(0.58, 0.19) * aa;
            float2 across = float2(-offset.y, offset.x);
            return 0.25 * (
                satinDrop(p + offset, aa * 0.52, ground, u, bands)
                + satinDrop(p - offset, aa * 0.52, ground, u, bands)
                + satinDrop(p + across, aa * 0.52, ground, u, bands)
                + satinDrop(p - across, aa * 0.52, ground, u, bands)
            );
        }

        """

    private static let emberSource = """
        static float4 sampleSkin(float a, constant float4 *skin) {
            float index = a * 20.37183271576;
            int i = int(floor(index));
            float f = fract(index);
            float4 p = skin[(i - 1) & 127], q = skin[i & 127];
            float4 r = skin[(i + 1) & 127], s = skin[(i + 2) & 127];
            return q + 0.5 * f * ((r - p) + f * ((2.0 * p - 5.0 * q + 4.0 * r - s) + f * (3.0 * (q - r) + s - p)));
        }

        static float ringDist(float2 p, constant float4 *skin) {
            float4 edge = sampleSkin(atan2(p.y, p.x + 0.000001), skin);
            return abs(length(p) - edge.x) - edge.y;
        }

        fragment float4 emberFragment(
            CanvasVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]], constant float4 *skin [[buffer(1)]]
        ) {
            float2 p = (in.position.xy - u.viewport.xy * 0.5) / u.viewport.z;
            float aa = 0.66 / u.viewport.z;
            float r = length(p);
            if (r > 24.4) return float4(0.0);
            float a = atan2(p.y, p.x + 0.000001);
            float4 edge = sampleSkin(a, skin);
            float t = u.motion.x;
            float d = abs(r - edge.x) - edge.y;
            if (d > 6.0) return float4(0.0);
            float uCoord = (r - edge.x) / edge.y;
            float spin = t * 0.68 + u.motion.z * 0.36;
            float arc = a - spin + 0.27 * edge.z;
            float curl = 3.0 * a - t * 0.86 + 0.54 * sin(2.0 * a + t) + 0.78 * edge.w;
            float flash = lamp(2.0 * arc + 0.61 * sin(curl));
            float vein = uCoord - 0.44 * sin(curl) - 0.19 * sin(5.0 * a + t * 1.19 + edge.z);
            float outer = uCoord - 0.64 - 0.12 * sin(curl);
            float cover = 1.0 - smoothstep(-aa, aa, d);
            float capsuleFade = 1.0 - smoothstep(22.8, 24.3, r);
            float shade = cover < 1.0
                ? mix(0.3, 0.44, u.shadow.w) * (1.0 - smoothstep(-1.4, 2.2, ringDist(p - float2(0.0, 1.5), skin))) * capsuleFade
                : 0.0;
            float2 dir = p / max(r, 0.0001);
            float lit = clamp(uCoord, -1.0, 1.0) * dot(dir, float2(-0.53, -0.85));
            float fold = mix(0.24 + 0.2 * flash, 0.55 + 0.24 * flash, smoothstep(-0.05, 0.05, vein));
            fold += 0.2 * lit + 0.18 * pow(flash, 2.0) * bell(outer * 2.6) + 0.12 * bell((vein - 0.42) * 3.0);
            fold -= 0.16 * bell((vein + 0.2) * 4.0) + 0.1 * uCoord * uCoord;
            float3 c = cut(fold, u);
            return over(ink(c, cover), ink(u.shadow.rgb, shade));
        }

        """

    private static let matrixSource = """
        struct CellVertex {
            float4 position [[position]];
            float2 offset;
            float light [[flat]];
            float edge [[flat]];
        };

        vertex CellVertex matrixVertex(
            uint id [[vertex_id]], uint instance [[instance_id]],
            constant Uniforms &u [[buffer(0)]], constant float4 *cells [[buffer(1)]]
        ) {
            float4 cell = cells[instance];
            float2 offset = float2(id & 1 ? 3.2 : -3.2, id & 2 ? 3.2 : -3.2);
            return {place(cell.xy + offset, u.viewport), offset, cell.z, cell.w};
        }

        fragment float4 matrixFragment(CellVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
            float light = in.light, edge = in.edge;
            float glow = sqrt(light);
            float size = 0.72 + 0.8 * glow;
            float d = length(in.offset) - size;
            float cover = saturate(0.5 - d * u.viewport.z);
            float strength = edge * (0.3 + 0.7 * smoothstep(0.05, 0.62, light));
            float2 n = in.offset / size;
            float lit = dot(n, float2(-0.53, -0.85));
            float lightTone = 0.62 - 0.52 * light + 0.2 * lit;
            float darkTone = 0.20 + 0.66 * light + 0.16 * lit;
            float3 c = pigment(mix(lightTone, darkTone, u.shadow.w), u);
            float shade = mix(0.22, 0.36, u.shadow.w) * light * edge * (1.0 - smoothstep(-0.7, 0.9, length(in.offset - float2(0.0, 0.7)) - size));
            return over(ink(c, cover * strength), ink(u.shadow.rgb, shade));
        }

        """

    private static let barSource = """
        struct BarVertex {
            float4 position [[position]];
            float2 point;
            float height [[flat]];
            float echo [[flat]];
            float power [[flat]];
        };

        vertex BarVertex barVertex(
            uint id [[vertex_id]], uint instance [[instance_id]],
            constant Uniforms &u [[buffer(0)]], constant float4 *bars [[buffer(1)]]
        ) {
            float4 bar = bars[instance];
            float reach = max(bar.y, bar.z) + 3.4;
            float2 point = float2(id & 1 ? 2.34 : -2.34, id & 2 ? reach : -reach);
            return {place(float2(bar.x, 0.0) + point, u.viewport), point, bar.y, bar.z, bar.w};
        }

        static float body2(float2 p, float reach, float width) {
            return metal::length(float2(p.x, max(abs(p.y) - reach, 0.0))) - width * 0.5;
        }

        static float stem(float2 p, float reach, float width, float scale) {
            return saturate(0.5 - body2(p, reach, width) * scale);
        }

        fragment float4 barsFragment(BarVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
            float2 p = in.point;
            float scale = u.viewport.z;
            float4 color = float4(0.0);
            if (in.echo > in.height + 0.6) {
                float3 echoColor = mix(u.pale.rgb, u.body.rgb, u.shadow.w);
                float echoAlpha = mix(0.6, 0.42, u.shadow.w);
                color = ink(echoColor, echoAlpha * stem(p, in.echo, 3.0, scale));
            }
            float shade = mix(0.26, 0.40, u.shadow.w) * (1.0 - smoothstep(-0.9, 1.1, body2(p - float2(0.0, 0.9), in.height, 3.13)));
            color = over(ink(u.shadow.rgb, shade), color);
            float x = p.x / 1.56, y = p.y / (in.height + 1.56);
            float lightLift = 0.2 * (1.0 - smoothstep(0.0, 0.5, in.power));
            float darkLift = 0.24 * smoothstep(0.0, 0.65, in.power);
            float baseTone = mix(0.36 + lightLift, 0.42 + darkLift, u.shadow.w);
            float3 c = pigment(baseTone - 0.13 * x - 0.24 * y, u);
            return over(ink(c, stem(p, in.height, 3.13, scale)), color);
        }

        """

    private static let waveShared = """
        static float rollingSine(float x, float offset, float facing) {
            return cos(x) * sin(offset) + sin(x) * cos(offset) * facing;
        }

        static float2 mistPoint(float4 point, float bank, float strand, float roll, constant Uniforms &u) {
            float x = point.x, facing = u.detail.x;
            float quarterTurn = M_PI_2_F;
            float crest = rollingSine(3.3 * x, -roll - 0.17 * strand, facing)
                + 0.29 * rollingSine(6.6 * x, roll + 0.34 * strand + quarterTurn, facing);
            float lobe = 1.0 + 0.21 * rollingSine(3.3 * x, 1.2 * bank + roll + quarterTurn, facing);
            float spread = (strand * (1.35 + 0.95 * rollingSine(2.9 * x, quarterTurn - roll, facing))
                + (bank - 1.0) * 2.5) * point.y;
            float y = point.y * (point.z * crest * lobe + spread) * (1.0 - 0.68 * u.motion.w);
            if (point.w > 0.0) {
                float phase = 39.0 * x + 0.83 * (0.31 * strand + bank) + 41.0 * u.motion.z;
                y += point.w * asin(sin(phase)) * M_2_PI_F;
            }
            if (abs(y) > 8.0) y = sign(y) * (8.0 + 7.0 * tanh((abs(y) - 8.0) / 7.0));
            return float2(x * 38.0, y);
        }

        static float rollOf(float bank, constant Uniforms &u) {
            return u.motion.x * (0.60 + 0.13 * bank) + 2.09 * bank;
        }

        """

    private static let waveSource = """
        struct WaveVertex {
            float4 position [[position]];
            float along;
            float distance;
            float halfWidth [[flat]];
            float opacity [[flat]];
        };

        vertex WaveVertex waveVertex(
            uint id [[vertex_id]], uint instance [[instance_id]],
            constant Uniforms &u [[buffer(0)]], constant float4 *points [[buffer(1)]],
            constant float4 *strokes [[buffer(2)]]
        ) {
            int last = int(u.detail.w) - 1;
            int index = int(id / 2);
            int before = max(index - 1, 0), after = min(index + 1, last);
            float4 stroke = strokes[instance];
            float bank = stroke.x, strand = stroke.y;
            float roll = rollOf(bank, u);
            float2 from = mistPoint(points[before], bank, strand, roll, u);
            float2 to = mistPoint(points[after], bank, strand, roll, u);
            float2 along = normalize(to - from);
            float2 point = mistPoint(points[index], bank, strand, roll, u);
            float side = id & 1 ? 1.0 : -1.0;
            float reach = stroke.z * 0.5 + 1.0 / u.viewport.z;
            point.y += side * reach / max(along.x, 0.65);
            return {
                place(point, u.viewport), point.x, side * reach * u.viewport.z,
                stroke.z * 0.5 * u.viewport.z, stroke.w
            };
        }

        fragment float4 waveFragment(WaveVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
            float at = (in.along + 38.0) / 76.0;
            float line = saturate(min(in.distance + 0.5, in.halfWidth) - max(in.distance - 0.5, -in.halfWidth));
            float hold = smoothstep(0.0, 0.3, min(at, 1.0 - at));
            return ink(u.pale.rgb, line * hold * in.opacity * 0.85);
        }

        """

    private static let ribbonSource = """
        struct RibbonVertex {
            float4 position [[position]];
            float low;
            float high;
            float turn;
            float slope;
            float along;
        };

        static float2 ribbonEdges(int index, float bank, float roll, constant Uniforms &u, constant float4 *points) {
            return float2(
                mistPoint(points[index], bank, -2.0, roll, u).y,
                mistPoint(points[index], bank, 2.0, roll, u).y
            );
        }

        vertex RibbonVertex ribbonVertex(
            uint id [[vertex_id]], constant Uniforms &u [[buffer(0)]], constant float4 *points [[buffer(1)]]
        ) {
            int last = int(u.detail.w) - 1;
            int index = int(id / 2);
            int beforeIdx = max(index - 1, 0), afterIdx = min(index + 1, last);
            float bank = u.detail.y;
            float shadow = u.detail.z;
            float roll = rollOf(bank, u);
            float2 e = ribbonEdges(index, bank, roll, u, points);
            float2 before = ribbonEdges(beforeIdx, bank, roll, u, points);
            float2 after = ribbonEdges(afterIdx, bank, roll, u, points);
            float run = 38.0 * (points[afterIdx].x - points[beforeIdx].x);
            float slope = (after.x + after.y - before.x - before.y) * 0.5 / run;
            float turn = e.y - e.x;
            float low = min(e.x, e.y) - 0.32;
            float high = max(e.x, e.y) + 0.32;
            float along = points[index].x;
            float pad = shadow > 0.0 ? 3.6 : 1.5 / u.viewport.z;
            float y = (id & 1) ? high + pad : low - pad;
            return {place(float2(along * 38.0, y), u.viewport), low, high, turn, slope, along};
        }

        fragment float4 ribbonFragment(RibbonVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
            float y = (in.position.y - u.viewport.y * 0.5) / u.viewport.z;
            float tilt = rsqrt(1.0 + in.slope * in.slope);
            float ends = smoothstep(1.0, 0.93, abs(in.along));
            if (u.detail.z > 0.0) {
                float q = y - 1.3;
                float d = max(in.low - q, q - in.high) * tilt;
                return ink(u.shadow.rgb, mix(0.24, 0.38, u.shadow.w) * ends * (1.0 - smoothstep(-1.2, 1.9, d)));
            }
            float cover = saturate(min(y - in.low, in.high - y) * tilt * u.viewport.z + 0.5) * ends;
            float middle = 0.5 * (in.low + in.high);
            float half2 = 0.5 * (in.high - in.low);
            float v = clamp((y - middle) / half2, -1.0, 1.0);
            float depth = 0.17 * (u.detail.y - 1.0);
            float t = 0.2 + 0.24 * step(0.0, in.turn) + 0.95 * depth + (v < -0.22 ? 0.18 : 0.0) * step(1.2, half2);
            return ink(cut(t, u), cover);
        }
        """
}
