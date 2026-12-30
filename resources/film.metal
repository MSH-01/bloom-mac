// Film simulation. Every pixel is carried through the photographic process wavelength by wavelength:
// light -> three emulsion layers -> developed dye -> enlarger -> paper -> eye.
// Constants arrive as one float array packed by lab.blood; keep the offsets in step with it.
#include <metal_stdlib>
using namespace metal;

constant int NW = 41;    // 380..780 nm in 10 nm steps
constant int NC = 128;   // points per curve
constant int O_INHIBIT = 64, O_CURVE = 448, O_PAPER = 832;
constant int O_BASE = 1216, O_DYE = 1257, O_PRINT = 1380, O_PBASE = 1503, O_PDYE = 1544, O_VIEW = 1667, O_SPOT = 1790;

// Full-resolution pixel of (0,0), microns per pixel; then the photo's size and the crop, for work done at the enlarger.
struct Region { float2 origin; float pitch; float seed; float2 photo, corner, frame, turn; };

static float curve(constant float *p, int table, int layer, float x, float x0, float dx) {
    float t = clamp((x - x0) / dx, 0.0f, float(NC - 1) - 0.001f);
    int i = int(t);
    constant float *c = p + table + layer * NC;
    return mix(c[i], c[i + 1], t - float(i));
}

struct Place { float2 centre, first; float2 turn; float outside; int quarters; }; // turn = (cos, sin); first = canvas position of pixel (0,0)

static float4 cubic(float t) { // Catmull-Rom weights
    float t2 = t * t, t3 = t2 * t;
    return float4(-0.5f * t3 + t2 - 0.5f * t, 1.5f * t3 - 2.5f * t2 + 1.0f, -1.5f * t3 + 2.0f * t2 + 0.5f * t, 0.5f * t3 - 0.5f * t2);
}

// Where a pixel of the photo stood upright is in the file, after so many quarter turns clockwise. `top` is the upright photo's last pixel.
static uint2 filed(int2 p, int quarters, int2 top) {
    p = clamp(p, int2(0), top);
    return uint2(quarters == 1 ? int2(p.y, top.x - p.x) : quarters == 2 ? top - p : quarters == 3 ? int2(top.y - p.y, p.x) : p);
}

// 0. Lay the photo in the frame: straightened about its centre, then cropped. Beyond the photo, edge pixels repeat.
kernel void place(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                  constant Place &m [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float2 size = float2(src.get_width(), src.get_height());
    if (m.quarters % 2) size = size.yx;
    float2 d = m.first + float2(g) + 0.5f - m.centre;
    float2 q = m.centre + float2(m.turn.x * d.x - m.turn.y * d.y, m.turn.y * d.x + m.turn.x * d.y);
    if (m.outside > 0.5f && (any(q < 0.0f) || any(q >= size))) { dst.write(float4(0, 0, 0, 1), g); return; }
    int2 top = int2(size) - 1;
    if (m.turn.y == 0.0f) { dst.write(float4(src.read(filed(int2(floor(q)), m.quarters, top)).rgb, 1.0f), g); return; }
    float2 at = q - 0.5f; int2 i = int2(floor(at)); float4 wx = cubic(at.x - i.x), wy = cubic(at.y - i.y);
    float3 sum = 0.0f;
    for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) sum += wx[x] * wy[y] * src.read(filed(i + int2(x - 1, y - 1), m.quarters, top)).rgb;
    dst.write(float4(max(sum, 0.0f), 1.0f), g);
}

// 1. Expose: undo the camera's display curve if there is one, then sum the light each layer absorbs.
kernel void expose(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                   constant float *p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float3 y = max(src.read(g).rgb, 0.0f);
    if (p[11] > 0.0f) {
        float grey = 0.184f, top = p[12];
        y = min(y, 1.0f);
        y = grey * pow((y / (top - y)) / (grey / (top - grey)), 1.0f / p[11]);
    }
    float3 e = float3(dot(float3(p[0], p[1], p[2]), y), dot(float3(p[3], p[4], p[5]), y), dot(float3(p[6], p[7], p[8]), y));
    dst.write(float4(max(e, 0.0f), 1.0f), g);
}

// 2. Halation: light that crossed the film, bounced off its back and exposed it again, red layer first.
kernel void halate(texture2d<float, access::read> e [[texture(0)]], texture2d<float, access::read> near [[texture(1)]],
                   texture2d<float, access::read> far [[texture(2)]], texture2d<float, access::write> dst [[texture(3)]],
                   constant float *p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float3 s = float3(p[38], p[39], p[40]);
    float3 back = 0.65f * near.read(g).rgb + 0.35f * far.read(g).rgb;
    dst.write(float4(e.read(g).rgb * (1.0f - s) + s * back, 1.0f), g);
}

// A diffusion filter on the lens: part of the light spreads out before it ever reaches the film.
kernel void veil(texture2d<float, access::read> e [[texture(0)]], texture2d<float, access::read> near [[texture(1)]],
                 texture2d<float, access::read> far [[texture(2)]], texture2d<float, access::write> dst [[texture(3)]],
                 constant float *p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    dst.write(float4(mix(e.read(g).rgb, 0.55f * near.read(g).rgb + 0.45f * far.read(g).rgb, p[51]), 1.0f), g);
}

// Dodging and burning, as log10 of the change in brightness wanted at this point.
static float held(constant float *p, constant Region &r, float2 g) {
    float2 at = r.origin + g + 0.5f;
    float2 c = at - 0.5f * r.photo, q = 0.5f * r.photo + float2(r.turn.x * c.x - r.turn.y * c.y, r.turn.y * c.x + r.turn.x * c.y); // as in place
    float sum = p[52] * smoothstep(0.35f, 1.0f, length((at - r.corner) / r.frame - 0.5f) * 1.41421f);
    for (int i = 0; i < int(p[53]); i++) {
        constant float *s = p + O_SPOT + i * 4;
        float d = length(q - float2(s[0], s[1]) * r.photo) / (s[2] * max(r.photo.x, r.photo.y));
        sum += s[3] * (1.0f - smoothstep(0.35f, 1.0f, d)); // a hand is never still, so edges are soft
    }
    return sum;
}

// 3. Development inhibitors released by each layer. They diffuse sideways, which sharpens edges and colour.
kernel void inhibit(texture2d<float, access::read> e [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                    constant float *p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float3 x = log10(max(e.read(g).rgb, 1e-6f) / 0.184f), d;
    for (int i = 0; i < 3; i++) d[i] = curve(p, O_INHIBIT, i, x[i], p[22], p[23]);
    dst.write(float4(d, 1.0f), g);
}

static uint hash(uint x) { x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; return x ^ (x >> 16); }

// 4. Grain field: unit gaussian noise tied to positions on the frame, so a crop shows the same grain as the whole.
kernel void noise(texture2d<float, access::write> dst [[texture(0)]], constant Region &r [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
    uint2 q = uint2(int2(r.origin) + int2(g) + 4096);
    uint h = hash(q.x + hash(q.y + hash(uint(r.seed))));
    float4 n;
    for (int k = 0; k < 2; k++) {
        float a = (float(hash(h + uint(k) * 2u + 1u) >> 8) + 0.5f) / 16777216.0f, b = float(hash(h + uint(k) * 2u + 2u) >> 8) / 16777216.0f;
        float m = sqrt(-2.0f * log(a));
        n[k * 2] = m * cos(2.0f * M_PI_F * b); n[k * 2 + 1] = m * sin(2.0f * M_PI_F * b);
    }
    dst.write(n, g);
}

// How granularity changes with density, relative to density 1.
// Colour negative: Kodak's published Vision3 curves, which peak in the toe. Slides: rises with density. Silver: Selwyn.
static float granularity(float d, float kind) {
    if (kind > 1.5f) return sqrt(d + 0.02f);
    if (kind > 0.5f) return pow(d + 0.02f, 0.75f);
    const float x[8] = { 0.0f, 0.05f, 0.10f, 0.25f, 0.50f, 0.75f, 1.0f, 1.5f }, y[8] = { 1.1f, 1.45f, 1.65f, 1.6f, 1.25f, 1.05f, 1.0f, 1.0f };
    for (int i = 1; i < 8; i++) if (d < x[i]) return mix(y[i - 1], y[i], (d - x[i - 1]) / (x[i] - x[i - 1]));
    return 1.0f;
}

// 5. Develop, print and view.
kernel void develop(texture2d<float, access::read> e [[texture(0)]], texture2d<float, access::read> inh [[texture(1)]],
                    texture2d<float, access::read> grain [[texture(2)]], texture2d<float, access::read> clump [[texture(3)]],
                    texture2d<float, access::write> dst [[texture(4)]],
                    constant float *p [[buffer(0)]], constant Region &r [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
    float3 x = log10(max(e.read(g).rgb, 1e-6f) / 0.184f), c = inh.read(g).rgb, d;
    float4 n = (grain.read(g) + clump.read(g)) * 0.70711f; // single dye clouds and clusters of them
    bool slide = p[9] > 0.5f, mono = p[10] > 0.5f;
    for (int i = 0; i < 3; i++) {
        float shifted = x[i] - dot(float3(p[13 + i * 3], p[14 + i * 3], p[15 + i * 3]), c);
        float v = curve(p, O_CURVE, i, shifted, p[22], p[23]);
        // Granularity is published at density 1 through a 48 micron aperture; scale it to this pixel's area.
        float shape = granularity(max(v, 0.0f), p[47]);
        float sigma = p[42 + i] * shape * 42.54f / r.pitch;
        // Clouds of different layers overlap a little, so their noise is partly shared.
        float z = mono ? n.w : 0.94f * n[i] + 0.34f * n.w; // the small shared part is an assumption
        d[i] = max(v + sigma * z, 0.0f);
    }
    float3 paper = 0.0f, out = 0.0f;
    float local = held(p, r, float2(g));
    if (!slide) {
        for (int w = 0; w < NW; w++) {
            float t = exp10(-(p[O_BASE + w] + d.x * p[O_DYE + w] + d.y * p[O_DYE + NW + w] + d.z * p[O_DYE + 2 * NW + w]));
            paper += t * float3(p[O_PRINT + w], p[O_PRINT + NW + w], p[O_PRINT + 2 * NW + w]);
        }
        float3 q;
        for (int i = 0; i < 3; i++) {
            float le = p[26 + i] + log10(max(paper[i], 1e-9f)) * p[30] + p[31] - local; // grey sits at p[26+i]; contrast pivots on it
            q[i] = curve(p, O_PAPER, i, le, p[24], p[25]);
        }
        for (int w = 0; w < NW; w++) {
            float t = exp10(-(p[O_PBASE + w] + q.x * p[O_PDYE + w] + q.y * p[O_PDYE + NW + w] + q.z * p[O_PDYE + 2 * NW + w]));
            out += t * float3(p[O_VIEW + w], p[O_VIEW + NW + w], p[O_VIEW + 2 * NW + w]);
        }
    } else {
        for (int w = 0; w < NW; w++) {
            float t = exp10(-(p[O_BASE + w] + d.x * p[O_DYE + w] + d.y * p[O_DYE + NW + w] + d.z * p[O_DYE + 2 * NW + w]));
            out += t * float3(p[O_VIEW + w], p[O_VIEW + NW + w], p[O_VIEW + 2 * NW + w]);
        }
        out = 0.184f * pow(max(out, 1e-6f) / 0.184f, p[30]) * exp2((p[31] + local) * 3.3219f);
    }
    if (mono) { // toned silver: warm or cool, strongest in the shadows
        float y = dot(out, float3(0.2126f, 0.7152f, 0.0722f)), k = p[29] * (1.0f - y);
        out = y * (1.0f + k * float3(0.30f, 0.0f, -0.42f));
    }
    dst.write(float4(out, 1.0f), g);
}

struct Finish { float4 r0, r1, r2, paper; int2 at, size; }; // the picture sits at `at`, `size` big, on a border of `paper`
// 6. To display: fit the colour into the output gamut by easing saturation instead of clipping hue, then encode.
kernel void finish(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                   constant Finish &m [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    int2 q = int2(g) - m.at;
    if (any(q < 0) || any(q >= m.size)) { dst.write(m.paper, g); return; }
    float3 s = src.read(uint2(q)).rgb;
    float3 c = float3(dot(m.r0.xyz, s), dot(m.r1.xyz, s), dot(m.r2.xyz, s));
    float y = clamp(dot(s, float3(0.2126f, 0.7152f, 0.0722f)), 0.0f, 1.0f); // s is linear sRGB whatever the output
    float lo = min3(c.x, c.y, c.z), hi = max3(c.x, c.y, c.z), k = 1.0f;
    if (lo < 0.0f) k = min(k, y / max(y - lo, 1e-6f));
    if (hi > 1.0f) k = min(k, (1.0f - y) / max(hi - y, 1e-6f));
    c = clamp(y + (c - y) * k, 0.0f, 1.0f);
    c = select(1.055f * pow(c, 1.0f / 2.4f) - 0.055f, c * 12.92f, c <= 0.0031308f);
    uint h = hash(g.x + hash(g.y)); // dither hides 8-bit banding in skies
    c += (float(h >> 8) / 16777216.0f - 0.5f) / 255.0f;
    dst.write(float4(c, 1.0f), g);
}
