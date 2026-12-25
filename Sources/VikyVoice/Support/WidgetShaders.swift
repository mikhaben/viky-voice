enum WidgetShader: String, CaseIterable, Sendable {
    case fluid
    case ember
    case matrix
    case bars
    case wave

    var vertexFunction: String {
        switch self {
        case .fluid, .ember: "canvasVertex"
        case .matrix: "matrixVertex"
        case .bars: "barVertex"
        case .wave: "waveVertex"
        }
    }

    var fragmentFunction: String { "\(rawValue)Fragment" }

    func addsLight(for finish: WidgetFinish) -> Bool {
        self == .wave && finish == .glow
    }

    static func source(for finish: WidgetFinish) -> String {
        switch finish {
        case .glow: source
        case .ink: WidgetInkShaders.source
        }
    }

    static let source = common + fluidSource + emberSource + matrixSource + barSource + waveSource

    private static let common = """
        #include <metal_stdlib>
        using namespace metal;

        struct Uniforms {
            float4 viewport;
            float4 motion;
            float4 tint;
            float4 detail;
        };

        struct CanvasVertex {
            float4 position [[position]];
        };

        static float bell(float x) { return exp(-x * x); }
        static float lamp(float x) { return 0.5 + 0.5 * cos(x); }
        static float sq(float x) { return x * x; }

        static float3 shine(float3 color, float amount) {
            return amount < 0.0 ? color * (1.0 + amount) : mix(color, float3(1.0), amount);
        }

        static float span(float at, float from, float to) { return saturate((at - from) / (to - from)); }

        static float4 over(float4 top, float4 bottom) { return top + bottom * (1.0 - top.a); }

        static float4 ink(float3 color, float alpha) { return float4(color * alpha, alpha); }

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
            float2 flow = float2(0.52 * t + 0.3 * x.x, -0.37 * t + 0.33 * y.x);
            float2 warp = float2(2.6 * q.y, 3.2 * q.x) + flow + float2(1.7, -0.5);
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

        static float3 studio(float3 r, float3 metal, float blur) {
            float e = -0.92 * r.y - 0.39 * r.x + 0.12;
            float sky = 0.46 + 0.55 * exp(-3.9 * max(e, 0.0)) + 0.72 * exp(-16.0 * abs(e));
            float bounce = smoothstep(0.06, 1.05, -e);
            float ground = 0.046 + bounce * bounce + 0.12 * bell((e + 0.09) * 19.0);
            float3 silver = float3(0.94, 0.96, 1.0);
            float3 floorLight = metal * metal * ground + 0.022 * silver + silver * 0.17 * bounce * bounce;
            float3 skyLight = mix(metal, silver, 0.43) * sky;
            float3 color = mix(floorLight, skyLight, smoothstep(-blur, blur, e));
            float key = dot(r, normalize(float3(-0.49, -0.74, 0.48)));
            float panel = smoothstep(0.85, 0.981, key) + 0.42 * smoothstep(0.954, 0.976, key);
            float strip = bell((r.x - 0.77 + 0.18 * r.y) * 13.0) * smoothstep(-0.24, 0.12, e);
            float fill = bell((r.x + 0.85 - 0.12 * r.y) * 16.0) * smoothstep(-0.85, -0.28, r.z);
            float back = smoothstep(0.22, 0.92, -r.z);
            float sill = bell((r.y - 0.53 - 0.29 * r.x) * 7.0) * back;
            color += silver * (panel + 0.86 * strip + 0.63 * fill + 0.82 * sill);
            color += mix(metal, silver, 0.5) * back * (0.31 + 0.23 * r.x);
            float3 hot = max(color - 0.79, float3(0.0));
            return min(color, float3(0.79)) + 0.21 * (1.0 - exp(-hot / 0.21));
        }

        static float4 mercury(float2 p, float aa, constant Uniforms &u, constant float4 *bands) {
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
            float d = radial - radius;
            if (d >= aa) return float4(0.0);
            float coverage = 1.0 - smoothstep(-aa, aa, d);
            float s = min(radial / radius, 1.0);
            float z = sqrt(max(0.0, 1.0 - s * s));
            float2 normalXY = dir * s - tangent * (s * s * s * slope / radius);
            float2 grad = waveSlope(p / base, u.motion.x, u.motion.y, bands);
            float3 n = normalize(float3(normalXY * (0.62 + 0.38 * s * s) - grad * z * z, z));
            float3 ray = 2.0 * n.z * n - float3(0.0, 0.0, 1.0);
            float3 metal = mix(u.tint.rgb, float3(1.0), pow(max(0.0, 1.0 - n.z), 4.0));
            return ink(studio(ray, metal, 0.012 + aa * 0.081), coverage);
        }

        static float fluidRadius(float2 p, float radial, constant Uniforms &u, constant float4 *bands) {
            float2 dir = p / max(radial, 0.0001);
            float2 tangent = float2(-dir.y, dir.x);
            float2 m2 = float2(dot(dir, float2(dir.x, -dir.y)), 2.0 * dir.x * dir.y);
            float2 m3 = dir * m2.x + tangent * m2.y;
            float2 m4 = dir * m3.x + tangent * m3.y;
            float2 m5 = dir * m4.x + tangent * m4.y;
            float4 a = float4(m2.x, m3.x, m4.x, m5.x);
            float4 b = float4(m2.y, m3.y, m4.y, m5.y);
            float4 x = bands[0], y = bands[1];
            float base = 12.35 + 5.3 * u.motion.y;
            float radius = base + dot(a * x + b * y, float4(1.0));
            float shudder = u.detail.x, age = u.detail.y;
            if (shudder > 0.0) {
                float lobe = 9.0 * atan2(p.y, p.x + 0.000001) + 40.0 * age;
                radius += shudder * base * (0.05 * sin(lobe) - 0.02 * (1.0 + sin(6.0 * age)));
            }
            return radius;
        }

        fragment float4 fluidFragment(
            CanvasVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]], constant float4 *bands [[buffer(1)]]
        ) {
            float2 p = (in.position.xy - u.viewport.xy * 0.5) / u.viewport.z;
            float radial = length(p);
            if (radial >= 20.5) return float4(0.0);
            float aa = 0.64 / u.viewport.z;
            float centerD = radial - fluidRadius(p, radial, u, bands);
            if (centerD >= 2.0 * aa) return float4(0.0);
            if (aa < 0.12) return mercury(p, aa, u, bands);
            float2 offset = float2(0.58, 0.19) * aa;
            float2 across = float2(-offset.y, offset.x);
            return 0.25 * (mercury(p + offset, aa * 0.52, u, bands) + mercury(p - offset, aa * 0.52, u, bands)
                + mercury(p + across, aa * 0.52, u, bands) + mercury(p - across, aa * 0.52, u, bands));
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

        static float filteredBell(float distance, float frequency, float footprint) {
            float blur = frequency * footprint;
            float peak = rsqrt(1.0 + blur * blur);
            return peak * bell(distance * frequency * peak);
        }

        static float4 ember(float2 p, float aa, constant Uniforms &uniforms, constant float4 *skin) {
            float r = length(p);
            if (r > 25.0) return float4(0.0);
            float a = atan2(p.y, p.x + 0.000001);
            float4 edge = sampleSkin(a, skin);
            float t = uniforms.motion.x, e = uniforms.motion.y;
            float radius = edge.x, tube = edge.y;
            float d = abs(r - radius) - tube;
            if (d > 4.5) return float4(0.0);
            float heat = uniforms.tint.a;
            float u = (r - radius) / tube;
            float footprint = aa * 0.62 / tube;
            float spin = t * 0.68 + uniforms.motion.z * 0.36;
            float arc = a - spin + 0.27 * edge.z;
            float curl = 3.0 * a - t * 0.86 + 0.54 * sin(2.0 * a + t) + 0.78 * edge.w;
            float flash = lamp(2.0 * arc + 0.61 * sin(curl));
            float vein = u - 0.44 * sin(curl) - 0.19 * sin(5.0 * a + t * 1.19 + edge.z);
            float flicker = lamp(7.0 * a - 1.6 * t + 1.6 * sin(3.0 * a + t * 1.2) + edge.w);
            float3 c = uniforms.tint.rgb;
            float3 pearl = mix(c, float3(1.0), 0.83);
            float3 hot = mix(pearl, float3(1.0, 0.37, 0.14), heat);
            float3 wine = mix(c * 0.23, float3(0.34, 0.0, 0.046), heat);
            float3 color = mix(wine, c, 0.16 + 0.45 * flash + 0.27 * lamp(4.0 * a + t - 3.0 * u));
            color += c * (0.62 * bell((vein + 0.29) * 2.9) + 0.40 * bell((u + 0.72) * 4.0));
            color *= 1.0 - 0.49 * filteredBell(vein - 0.21, 6.0, footprint);
            color += hot * (0.26 + 0.57 * flicker) * filteredBell(vein, 10.0, footprint);
            float outer = u - 0.64 - 0.12 * sin(curl);
            float inner = u + 0.64 + 0.17 * cos(2.0 * a + t + edge.z);
            float key = pow(flash, 5.0);
            float kick = pow(lamp(2.0 * a + 1.13 * t + 0.44 * sin(curl)), 6.0);
            float sheen = key * bell(outer * 3.4) + kick * bell(inner * 4.5);
            color += hot * sheen + mix(pearl, float3(1.0, 0.9, 0.74), heat) * sheen * sheen * (0.62 + 0.64 * flicker);
            color += mix(c, hot, flash) * 0.82 * bell((d + 0.2) / max(0.25, aa));
            color += pearl * pow(flicker, 5.0) * filteredBell(u + 0.1, 12.0, footprint) * flash;
            color += pearl * pow(lamp(arc - 0.18), 34.0) * filteredBell(outer + 0.32, 9.0, footprint);
            color += hot * pow(lamp(3.0 * a + t + curl), 4.0) * filteredBell(inner - 0.25, 8.0, footprint);
            float cover = 1.0 - smoothstep(-aa, aa, d);
            float glow = (0.22 + 0.20 * e) * exp(-max(0.0, d) * 1.12) * (1.0 - cover)
                * smoothstep(0.0, 2.1, 23.0 - r) * (1.0 - smoothstep(2.3, 4.5, d));
            return float4(min(color, float3(1.0)) * cover + c * glow, cover + glow);
        }

        fragment float4 emberFragment(
            CanvasVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]], constant float4 *skin [[buffer(1)]]
        ) {
            float2 p = (in.position.xy - u.viewport.xy * 0.5) / u.viewport.z;
            float aa = 0.66 / u.viewport.z;
            return ember(p, aa, u, skin);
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
            float3 tint = u.tint.rgb;
            float light = in.light, edge = in.edge;
            float4 color = float4(0.0);
            if (light > 0.2 && edge > 0.34) {
                float at = length(in.offset) / 3.16;
                float3 hue = mix(shine(tint, 0.2), tint, span(at, 0.0, 0.46));
                float alpha = at < 0.46 ? mix(0.8, 0.28, at / 0.46) : mix(0.28, 0.0, span(at, 0.46, 1.0));
                color = ink(hue, alpha * edge * 0.63 * light);
            }
            float size = 0.82 + (0.44 + 0.16 * edge) * sqrt(light);
            float2 p = in.offset / size;
            float2 focus = float2(-0.26, -0.38);
            float2 q = p - focus;
            float reach = 1.0 - dot(focus, focus);
            float along = -dot(q, focus);
            float at = saturate((sqrt(along * along + reach * dot(q, q)) - along) / reach);
            float3 lens = mix(shine(tint, 0.72), shine(tint, 0.22), span(at, 0.0, 0.45));
            lens = mix(lens, tint, span(at, 0.45, 0.82));
            lens = mix(lens, shine(tint, -0.22), span(at, 0.82, 1.0));
            float cover = saturate(0.5 - (length(p) - 1.0) * size * u.viewport.z);
            color = over(ink(lens, cover * edge * (0.28 + 0.72 * sqrt(light))), color);
            if (light > 0.32) color = over(ink(shine(tint, 0.94), cover * edge * 0.85 * pow(light, 2.8)), color);
            return color;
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
            float reach = max(bar.y, bar.z) + 2.8;
            float2 point = float2(id & 1 ? 2.34 : -2.34, id & 2 ? reach : -reach);
            return {place(float2(bar.x, 0.0) + point, u.viewport), point, bar.y, bar.z, bar.w};
        }

        static float stem(float2 p, float length, float width, float scale) {
            float d = metal::length(float2(p.x, max(abs(p.y) - length, 0.0))) - width * 0.5;
            return saturate(0.5 - d * scale);
        }

        fragment float4 barsFragment(BarVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
            float3 tint = u.tint.rgb;
            float scale = u.viewport.z, power = in.power;
            float2 p = in.point;
            float3 shade = shine(tint, -0.15), glint = shine(tint, 0.94);
            float4 color = float4(0.0);
            if (in.echo > in.height + 0.6) color = ink(shade, 0.15 * stem(p, in.echo, 2.98, scale));
            color = over(ink(shade, power * 0.24 * stem(p, in.height, 4.45, scale)), color);

            float x = (p.x + 1.6) / 3.2;
            float3 face = mix(shade, shine(tint, 0.22), span(x, 0.0, 0.18));
            face = mix(face, shine(tint, 0.34), span(x, 0.18, 0.38));
            face = mix(face, shine(tint, 0.04), span(x, 0.38, 0.66));
            face = mix(face, shine(tint, -0.28), span(x, 0.66, 1.0));
            float body = 0.66 + 0.34 * saturate(2.9 * power);
            color = over(ink(face, body * stem(p, in.height, 3.13, scale)), color);

            float rim = in.height + 1.57;
            float y = (p.y + rim) / (2.0 * rim);
            float4 gloss = mix(float4(glint, 1.0), float4(shine(tint, 0.57), 0.81), span(y, 0.0, 0.13));
            gloss = mix(gloss, float4(shine(tint, 0.05), 0.02), span(y, 0.13, 0.48));
            gloss = mix(gloss, float4(shine(tint, 0.3), 0.15), span(y, 0.48, 0.72));
            gloss = mix(gloss, float4(shine(tint, 0.89), 0.78), span(y, 0.72, 1.0));
            color = over(ink(gloss.rgb, gloss.a * (0.28 + 0.53 * power) * stem(p, in.height, 3.06, scale)), color);

            float2 cap = p + float2(0.0, in.height);
            float turn = abs(atan2(cap.y, cap.x) + 1.978);
            float arc = saturate(0.5 - (abs(length(cap) - 1.04) - 0.19) * scale) * (1.0 - smoothstep(0.82, 1.0, turn));
            return over(ink(glint, (0.15 + 0.35 * power) * arc), color);
        }

        """

    private static let waveSource = """
        struct WaveVertex {
            float4 position [[position]];
            float x;
            float distance;
            float halfWidth [[flat]];
            float opacity [[flat]];
            float pocket [[flat]];
            float haze [[flat]];
        };

        static float rollingSine(float x, float offset, float facing) {
            return cos(x) * sin(offset) + sin(x) * cos(offset) * facing;
        }

        static float2 mistPoint(float4 point, float bank, float strand, float roll, constant Uniforms &u) {
            float x = point.x, facing = u.detail.x;
            float quarterTurn = M_PI_2_F;
            float crest = rollingSine(3.3 * x, -roll - 0.17 * strand, facing)
                + 0.29 * rollingSine(6.6 * x, roll + 0.34 * strand + quarterTurn, facing);
            float lobe = 1.0 + 0.21 * rollingSine(3.3 * x, 1.2 * bank + roll + quarterTurn, facing);
            float spread = strand * (1.35 + 0.95 * rollingSine(2.9 * x, quarterTurn - roll, facing))
                + (bank - 1.0) * 2.5;
            float y = point.y * (point.z * crest * lobe + spread) * (1.0 - 0.68 * u.motion.w);
            if (point.w > 0.0) {
                float phase = 39.0 * x + 0.83 * (0.31 * strand + bank) + 41.0 * u.motion.z;
                y += point.w * asin(sin(phase)) * M_2_PI_F;
            }
            if (abs(y) > 12.0) y = sign(y) * (12.0 + 3.0 * tanh((abs(y) - 12.0) / 3.0));
            return float2(x * 38.0, y);
        }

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
            float roll = u.motion.x * (0.60 + 0.13 * bank) + 2.09 * bank;
            float pocket = 0.5 + (0.02 + 0.23 * cos(roll * 0.72)) * u.detail.x;
            float2 from = mistPoint(points[before], bank, strand, roll, u);
            float2 to = mistPoint(points[after], bank, strand, roll, u);
            float2 along = normalize(to - from);
            float2 point = mistPoint(points[index], bank, strand, roll, u);
            float side = id & 1 ? 1.0 : -1.0;
            float reach = stroke.z * 0.5 + 1.0 / u.viewport.z;
            point.y += side * reach / max(along.x, 0.65);
            return {
                place(point, u.viewport), point.x, side * reach * u.viewport.z,
                stroke.z * 0.5 * u.viewport.z, stroke.w, pocket, stroke.z > 1.0 ? 1.0 : 0.0
            };
        }

        fragment float4 waveFragment(WaveVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
            float at = (in.x + 38.0) / 76.0;
            float drift = min(span(at, 0.0, in.pocket), 1.0 - span(at, in.pocket, 1.0));
            float cover, alpha, light;
            if (in.haze > 0.0) {
                float radius = abs(in.distance) / in.halfWidth;
                cover = exp(-2.8 * radius * radius) * (1.0 - smoothstep(0.8, 1.0, radius));
                alpha = 0.90 * pow(drift, 0.68) * (1.0 + 0.38 * u.motion.y);
                light = drift * (0.18 - 0.08 * u.motion.y);
            } else {
                cover = min(in.distance + 0.5, in.halfWidth) - max(in.distance - 0.5, -in.halfWidth);
                alpha = 0.83 * pow(drift, 1.25);
                light = drift * drift * (0.43 - 0.18 * u.motion.y);
            }
            float3 color = shine(u.tint.rgb, light * (1.0 - 0.8 * u.motion.w));
            return ink(color, alpha * in.opacity * saturate(cover) * (1.0 - 0.5 * u.motion.w));
        }
        """
}
