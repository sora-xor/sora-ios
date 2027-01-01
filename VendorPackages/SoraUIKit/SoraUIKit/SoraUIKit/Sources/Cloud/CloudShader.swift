import simd

/// One grain of a cloud, as the shader reads it.
struct CloudGrain: Equatable {
    /// Its place in points: x to the right, y down, z towards the eye. w: its radius.
    var place = SIMD4<Float>(repeating: 0)
    /// The dye, and how much of it there is: 0 is plain pearl.
    var ink = SIMD4<Float>(1, 1, 1, 0)
    /// x: a number of its own, 0...1. y: when it sets out on its way here, 0...1. z: how far from
    /// the middle it lies. w: the piece or part it belongs to, -1 for none.
    var trait = SIMD4<Float>(0, 0, 0, -1)
}

/// The sheet of grains over the Wallet's rings. Matches `Sheet` in the source, field for field.
struct CloudSheetUniforms {
    static let pieceLimit = PearlChartUniforms.groupLimit
    /// x, y: size; z: pixels per point; w: how far the eye is.
    var view = SIMD4<Float>(repeating: 0)
    /// x, y: the mark's centre; z: 1 on a dark page; w: seconds.
    var center = SIMD4<Float>(repeating: 0)
    /// x, y: how far a grain slides per point of height; z, w: how far the lamp has moved.
    var pose = SIMD4<Float>(repeating: 0)
    /// x: how far the grains have come; y: the flare; z: how much a choice stands out; w: down to here they are quiet.
    var state = SIMD4<Float>(repeating: 0)
    /// As the rings': two waves, how far out and how strong.
    var ripples = SIMD4<Float>(repeating: 0)
    /// x: how high the sheet swells; y: how long its waves are; z: the reading pulse's clock, below 0 when there is none;
    /// w: how much of the chart has been laid.
    var swell = SIMD4<Float>(repeating: 0)
    /// Per piece of the outer ring. x: how much of its dye it keeps; y: how far it stands up.
    var pieces = [SIMD4<Float>](repeating: SIMD4(1, 0, 0, 0), count: pieceLimit)

    var packed: [SIMD4<Float>] { [view, center, pose, state, ripples, swell] + pieces }
}

/// A ball of grains. Matches `Globe`.
struct CloudGlobeUniforms {
    static let partLimit = 4
    var view = SIMD4<Float>(repeating: 0)
    /// x, y: the ball's centre; z: 1 on a dark page; w: the half that is drawn, -1 behind and 1 before.
    var center = SIMD4<Float>(repeating: 0)
    /// x: turned about the upright axis; y: about the level one; w: the ball's radius.
    var turn = SIMD4<Float>(repeating: 0)
    /// z, w: how far the lamp has moved.
    var pose = SIMD4<Float>(repeating: 0)
    /// x: how far the grains have come; y: the flare; z: how faint the far side is.
    var state = SIMD4<Float>(repeating: 0)

    var packed: [SIMD4<Float>] { [view, center, turn, pose, state] }
}

/// The strings of grains that hang from a chart's line. Matches `Curtain`.
struct CloudCurtainUniforms {
    static let places = 96
    var view = SIMD4<Float>(repeating: 0)
    /// The line's area: left, top, width, height.
    var area = SIMD4<Float>(repeating: 0)
    var pose = SIMD4<Float>(repeating: 0)
    /// x: seconds the line takes to be drawn; y: seconds since it began; z: the finger's place, below 0 when lifted; w: its hold.
    var state = SIMD4<Float>(repeating: 0)
    var ink = SIMD4<Float>(repeating: 0)
    /// The line's heights at evenly spaced places, 0 at the bottom and 1 at the top.
    var heights = [SIMD4<Float>](repeating: .zero, count: places / 4)

    var packed: [SIMD4<Float>] { [view, area, pose, state, ink] + heights }
}

/// Clouds of grains in space: beads of mother of pearl, some of them dyed, under the same lamp as the rings. Every grain
/// has a height, so the cloud shows its depth as soon as the phone turns. Android works the same formulas out in
/// `CloudMath.kt`: change both.
enum CloudShader {
    static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct Grain {
        float4 place;
        float4 ink;
        float4 trait;
    };

    struct Bead {
        float4 position [[position]];
        float size [[point_size]];
        float4 ink;
        float4 look;    // x: how much of it is there; y: how soft; z: its own number; w: its radius in pixels
        float2 glance;
        float4 lamp;    // xy: how far the lamp has moved; z: 1 on a dark page; w: the flare
    };

    static float sat(float x) { return clamp(x, 0.0, 1.0); }

    static float ss(float a, float b, float x) {
        float t = clamp((x - a) / (b - a), 0.0, 1.0);
        return t * t * (3.0 - 2.0 * t);
    }

    static float2 spun(float2 p, float a) { return float2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)); }

    static float3 lampAt(float2 moved) { return normalize(float3(-0.44 + moved.x, -0.58 + moved.y, 0.70)); }

    static Bead nowhere() {
        Bead out;
        out.position = float4(9.0, 9.0, 0.0, 1.0);
        out.size = 1.0;
        out.ink = float4(0.0);
        out.look = float4(0.0, 0.0, 0.0, 1.0);
        out.glance = float2(0.0);
        out.lamp = float4(0.0);
        return out;
    }

    static float4 placed(float2 at, float2 size) { return float4(at.x / size.x * 2.0 - 1.0, 1.0 - at.y / size.y * 2.0, 0.0, 1.0); }

    // ---- the sheet over the rings

    struct Sheet {
        float4 view;
        float4 center;
        float4 pose;
        float4 state;
        float4 ripples;
        float4 swell;
        float4 pieces[12];
    };

    // Three long waves that never fall into step: 0 in a trough, 1 on a crest. Their clock comes round every 2 pi / 0.15 s.
    static float swellAt(float2 p, float r, float t, float size) {
        float a = atan2(p.y, p.x);
        float v = 0.5 * sin(r / size - 0.9 * t) + 0.32 * sin(3.0 * a + r / (1.9 * size) + 0.45 * t)
            + 0.28 * sin((0.8 * p.x - 0.6 * p.y) / (1.4 * size) - 0.6 * t);
        v = sat(0.5 + 0.5 * v);
        return v * v;
    }

    static float crest(float at, float4 waves) {
        float a = (waves.x - at) / 34.0;
        float b = (waves.z - at) / 34.0;
        return waves.y * exp(-a * a) + waves.w * exp(-b * b);
    }

    // The pulse that runs out through the discs while balances are read, at this distance from the mark.
    static float pulseAt(float r, float clock) {
        if (clock < 0.0) return 0.0;
        float index = 3.0 + 0.5 * (sqrt(625.0 + 4.0 * max(r - 101.0, 0.0)) - 25.0);
        float x = fract(clock / 1.9) * 14.0 - 2.5 - index;
        return exp(-0.9 * x * x) * ss(0.0, 0.2, clock) * ss(11.0, 7.0, index);
    }

    struct SheetPoint { float3 at; float come; float high; float strength; float lift; float dye; };

    static SheetPoint sheetPoint(Grain g, constant Sheet &u) {
        SheetPoint s;
        float r = g.trait.z;
        int piece = int(g.trait.w + 0.5);
        s.strength = g.trait.w < -0.5 ? 0.0 : u.pieces[piece].x;
        s.lift = g.trait.w < -0.5 ? 0.0 : u.pieces[piece].y;
        s.come = sat((u.state.x - 0.5 * g.trait.y) / 0.5);
        // The dye runs out along the sheet as its piece of the ring is laid, clockwise from the top.
        float turn = fract((atan2(g.place.y, g.place.x) + 1.57079633) / 6.2831853);
        s.dye = g.ink.w * mix(1.0, s.strength, u.state.z) * ss(turn, turn + 0.08, u.swell.w * 1.08);
        float wave = swellAt(g.place.xy, r, u.center.w, u.swell.y);
        float ripple = crest(r, u.ripples);
        float pulse = pulseAt(r, u.swell.z);
        s.high = sat(wave + 0.8 * ripple + 0.5 * pulse);
        float out = 1.0 - pow(1.0 - s.come, 3.0);
        float2 p = spun(g.place.xy, (out - 1.0) * (0.7 + 0.5 * g.trait.x)) * mix(70.0 / r, 1.0, out);
        p += p / max(length(p), 1.0) * 9.0 * ripple;
        s.at = float3(p, g.place.z + u.swell.x * wave + 34.0 * ripple * (0.5 + g.trait.x) + 12.0 * pulse + 16.0 * s.lift);
        return s;
    }

    vertex Bead sheetVertex(uint id [[vertex_id]], constant Grain *grains [[buffer(0)]], constant Sheet &u [[buffer(1)]]) {
        Grain g = grains[id];
        SheetPoint s = sheetPoint(g, u);
        if (s.come <= 0.0) return nowhere();
        float near = u.view.w / max(u.view.w - s.at.z, 40.0);
        float2 at = u.center.xy + s.at.xy * near + u.pose.xy * s.at.z;
        float r = g.place.w * (0.70 + 0.95 * s.high) * near * (1.0 + 0.35 * s.lift) * ss(0.0, 0.25, s.come);
        // While something is chosen, what does not belong to it is plain pearl that stands back.
        float kept = mix(1.0, mix(0.25, 1.0, s.strength), u.state.z);
        Bead out;
        out.position = placed(at, u.view.xy);
        out.size = 2.0 * r * u.view.z + 2.0;
        out.ink = float4(g.ink.xyz, s.dye);
        out.look = float4(ss(0.0, 0.3, s.come) * kept * mix(0.35, 1.0, ss(u.state.w - 18.0, u.state.w + 14.0, at.y)) * (0.78 + 0.22 * s.high),
                          0.0, g.trait.x, r * u.view.z);
        out.glance = u.pose.zw * 2.0 + s.at.xy * 0.006;
        out.lamp = float4(u.pose.zw, u.center.z, u.state.y);
        return out;
    }

    // The shadow a grain throws on the shell: the higher it is, the farther away and the softer.
    vertex Bead sheetShadowVertex(uint id [[vertex_id]], constant Grain *grains [[buffer(0)]], constant Sheet &u [[buffer(1)]]) {
        Grain g = grains[id];
        SheetPoint s = sheetPoint(g, u);
        if (s.come <= 0.0) return nowhere();
        float3 light = lampAt(u.pose.zw);
        float2 at = u.center.xy + s.at.xy - light.xy / light.z * s.at.z * 0.62;
        float bead = g.place.w * (0.70 + 0.95 * s.high);
        float blur = 0.8 + 0.085 * s.at.z;
        float r = bead + blur;
        Bead out;
        out.position = placed(at, u.view.xy);
        out.size = 2.0 * r * u.view.z + 2.0;
        out.ink = float4(g.ink.xyz, s.dye);
        out.look = float4(0.72 * sat(1.7 * bead * bead / (r * r)) * ss(0.2, 0.9, s.come) * mix(1.0, s.strength, u.state.z)
                              * mix(0.35, 1.0, ss(u.state.w - 18.0, u.state.w + 14.0, at.y)),
                          blur / r, 0.0, r * u.view.z);
        out.glance = float2(0.0);
        out.lamp = float4(u.pose.zw, u.center.z, 0.0);
        return out;
    }

    // ---- the ball

    struct Globe {
        float4 view;
        float4 center;
        float4 turn;
        float4 pose;
        float4 state;
    };

    static float3 turned(float3 p, float yaw, float pitch) {
        float3 a = float3(p.x * cos(yaw) + p.z * sin(yaw), p.y, p.z * cos(yaw) - p.x * sin(yaw));
        return float3(a.x, a.y * cos(pitch) - a.z * sin(pitch), a.z * cos(pitch) + a.y * sin(pitch));
    }

    vertex Bead globeVertex(uint id [[vertex_id]], constant Grain *grains [[buffer(0)]], constant Globe &u [[buffer(1)]]) {
        Grain g = grains[id];
        float come = sat((u.state.x - 0.55 * g.trait.y) / 0.45);
        if (come <= 0.0) return nowhere();
        float out1 = 1.0 - pow(1.0 - come, 3.0);
        // From far out it swings in round the upright axis.
        float3 p = g.place.xyz * mix(1.8 + 1.4 * g.trait.x, 1.0, out1);
        p.xz = spun(p.xz, (1.0 - out1) * (1.4 + 1.2 * g.trait.x));
        float3 q = turned(p, u.turn.x, u.turn.y);
        if ((q.z > 0.0) != (u.center.w > 0.0)) return nowhere();
        float near = u.view.w / max(u.view.w - q.z, 40.0);
        float2 at = u.center.xy + q.xy * near;
        float r = g.place.w * near * ss(0.0, 0.25, come);
        float front = sat(0.5 + 0.5 * q.z / u.turn.w);
        float shown = mix(u.state.z, 1.0, front) * ss(0.0, 0.3, come);
        Bead out;
        out.position = placed(at, u.view.xy);
        out.size = 2.0 * r * u.view.z + 2.0;
        out.ink = g.ink;
        out.look = float4(shown, 0.0, g.trait.x, r * u.view.z);
        out.glance = u.pose.zw * 2.0 + q.xy * 0.006;
        out.lamp = float4(u.pose.zw, u.center.z, u.state.y);
        return out;
    }

    // ---- the strings of grains under a line

    struct Curtain {
        float4 view;
        float4 area;
        float4 pose;
        float4 state;
        float4 ink;
        float4 heights[24];
    };

    static float heightAt(float x, constant Curtain &u) {
        float at = clamp(x, 0.0, 1.0) * 95.0;
        int i = min(int(at), 94);
        float a = u.heights[i / 4][i % 4];
        float b = u.heights[(i + 1) / 4][(i + 1) % 4];
        return mix(a, b, at - float(i));
    }

    // place.x: where along the line, 0...1; place.y: how far down its string, in points; place.z: how near the eye.
    vertex Bead curtainVertex(uint id [[vertex_id]], constant Grain *grains [[buffer(0)]], constant Curtain &u [[buffer(1)]]) {
        Grain g = grains[id];
        float x = g.place.x;
        float line = u.area.y + (1.0 - heightAt(x, u)) * u.area.w;
        float room = max(u.view.y - line, 1.0);
        float down = g.place.y / room;
        if (down >= 1.0) return nowhere();
        // Each grain drops down its string once the line has got here, the lower ones later.
        float since = u.state.y - u.state.x * (1.0 - pow(1.0 - x, 1.0 / 3.0)) - 0.35 * down - 0.10 * g.trait.x;
        float fall = 1.0 - exp(-7.0 * max(since, 0.0)) * cos(9.0 * max(since, 0.0));
        if (since <= 0.0) return nowhere();
        float2 at = float2(u.area.x + x * u.area.z, line + g.place.y * fall);
        // The strings swing with the phone, the lower the wider, and part under the finger.
        at += u.pose.xy * (g.place.z + 26.0 * down);
        float off = (x - u.state.z) * u.area.z;
        float held = u.state.w * exp(-off * off / 900.0);
        at.x += off * 0.35 * held;
        float r = g.place.w * (1.0 - 0.45 * down) * (1.0 + 0.7 * held);
        Bead out;
        out.position = placed(at, u.view.xy);
        out.size = 2.0 * r * u.view.z + 2.0;
        out.ink = float4(u.ink.xyz, g.ink.w);
        float beyond = u.state.w > 0.0 && x > u.state.z + 0.004 ? mix(1.0, 0.3, u.state.w) : 1.0;
        out.look = float4(pow(1.0 - down, 1.3) * beyond * sat(since * 5.0), 0.0, g.trait.x, r * u.view.z);
        out.glance = u.pose.zw * 2.0 + at * 0.004;
        out.lamp = float4(u.pose.zw, u.ink.w, 0.0);
        return out;
    }

    // ---- what a grain looks like: a small ball of pearl, or of dyed shell

    fragment float4 beadFragment(Bead in [[stage_in]], float2 spot [[point_coord]]) {
        float r = max(in.look.w, 0.35);
        float2 p = (spot * 2.0 - 1.0) * (r + 1.0) / r;
        float d = length(p);
        float cover = ss(1.0 + 0.55 / r, 1.0 - 0.55 / r, d);
        if (cover <= 0.0) discard_fragment();
        float3 n = float3(p, sqrt(max(1.0 - min(d * d, 1.0), 0.0)));
        float3 light = lampAt(in.lamp.xy);
        float phase = in.look.z + 0.55 * dot(in.glance, float2(0.8, 0.6)) + 0.35 * n.x + 0.25 * n.y;
        float3 hue = 0.5 + 0.5 * cos(6.2831853 * (phase + float3(0.0, 0.36, 0.58)));
        hue -= (hue.x + hue.y + hue.z) / 3.0;
        float3 pearl = mix(float3(0.955, 0.945, 0.935), float3(0.70, 0.69, 0.72), in.lamp.z) + hue * 0.13;
        float3 body = mix(pearl, in.ink.xyz + hue * 0.10, in.ink.w);
        float3 low = mix(float3(0.60, 0.55, 0.54), body * 0.55, in.ink.w);
        float3 col = mix(low * body, body, ss(0.0, 0.75, sat(dot(n, light))));
        // A little light comes through at the far rim, as it does in pearl.
        col += 0.10 * hue * ss(0.6, 1.0, d) + 0.10 * body * ss(0.75, 1.0, d) * sat(-dot(n.xy, light.xy));
        col += 0.85 * pow(sat(dot(n, normalize(light + float3(0.0, 0.0, 1.0)))), 38.0) + 0.35 * in.lamp.w;
        float a = cover * in.look.x;
        return float4(min(col, 1.0) * a, a);
    }

    fragment float4 shadowFragment(Bead in [[stage_in]], float2 spot [[point_coord]]) {
        float a = in.look.x * ss(1.0, 1.0 - in.look.y * 1.6, length(spot * 2.0 - 1.0));
        float3 shade = mix(mix(float3(0.36, 0.29, 0.28), in.ink.xyz * 0.45, 0.6 * in.ink.w), float3(0.0), in.lamp.z);
        return float4(shade * a, a);
    }
    """#
}
