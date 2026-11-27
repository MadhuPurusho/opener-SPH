// Compiled with the viewport's shared particle and texture definitions.
struct LiquidUniforms {
    float4 originCell;
    float4 eyeSupport;
    float4 rayRight;
    float4 rayUp;
    float4 rayForward;
    uint4 sizeCount;
};

constant float surfaceDensity = 0.24f;

vertex Point debrisVertex(const device Vertex* vertices [[buffer(0)]],
                          constant Uniforms& view [[buffer(1)]],
                          constant MappedBody* maps [[buffer(2)]],
                          constant LiquidUniforms& volume [[buffer(3)]],
                          texture3d<half> density [[texture(1)]],
                          uint id [[vertex_id]]) {
    const Vertex sample = vertices[id];
    Point point = makePoint(sample, view, maps);
    const float3 extent = float3(volume.sizeCount.xyz) * volume.originCell.w;
    const float3 uv = (sample.position.xyz - volume.originCell.xyz) / extent;
    constexpr sampler field(coord::normalized, address::clamp_to_edge, filter::linear);
    if (all(uv > 0) && all(uv < 1) && density.sample(field, uv, level(0)).w >= surfaceDensity) {
        point.position = float4(2, 2, 2, 1);
    }
    return point;
}

kernel void depositParticles(device const Vertex* particles [[buffer(0)]],
                             device atomic_uint* accum [[buffer(1)]],
                             constant LiquidUniforms& volume [[buffer(2)]],
                             constant uint4& selection [[buffer(3)]],
                             constant MappedBody* maps [[buffer(4)]],
                             texture2d_array<float> atlas [[texture(0)]],
                             uint index [[thread_position_in_grid]]) {
    if (index >= volume.sizeCount.w) return;
    Vertex particle = particles[index];
    uint body = particle.colorAndBody.w;
    float3 color = as_type<float4>(particle.colorAndBody).rgb;
    for (uint i = 0; i < selection.z; ++i) {
        if (maps[i].idLayer.x == body) {
            color = sampleMap(atlas, particle.position.xyz - maps[i].center.xyz, maps[i].idLayer.y);
            break;
        }
    }
    color = saturate(selectionColor(heatedColor(color, particle.position.w, selection.w), body, selection));
    float3 p = (particle.position.xyz - volume.originCell.xyz) / volume.originCell.w - 0.5f;
    float support = volume.eyeSupport.w;
    int3 size = int3(volume.sizeCount.xyz);
    if (any(p < -support) || any(p > float3(size - 1) + support)) return;
    int3 lo = clamp(int3(ceil(p - support)), int3(0), size - 1);
    int3 hi = clamp(int3(floor(p + support)), int3(0), size - 1);
    for (int z = lo.z; z <= hi.z; ++z) {
        for (int y = lo.y; y <= hi.y; ++y) {
            for (int x = lo.x; x <= hi.x; ++x) {
                float3 offset = p - float3(x, y, z);
                float w = max(0.0f, 1.0f - dot(offset, offset) / (support * support));
                uint weight = uint(512 * w * w * w);
                if (weight == 0) continue;
                uint slot = 4 * uint((z * size.y + y) * size.x + x);
                atomic_fetch_add_explicit(&accum[slot], weight, memory_order_relaxed);
                atomic_fetch_add_explicit(&accum[slot + 1], uint(weight * color.r), memory_order_relaxed);
                atomic_fetch_add_explicit(&accum[slot + 2], uint(weight * color.g), memory_order_relaxed);
                atomic_fetch_add_explicit(&accum[slot + 3], uint(weight * color.b), memory_order_relaxed);
            }
        }
    }
}

kernel void resolveDensity(device const uint4* accum [[buffer(0)]],
                           constant LiquidUniforms& volume [[buffer(1)]],
                           texture3d<half, access::write> density [[texture(0)]],
                           uint index [[thread_position_in_grid]]) {
    uint3 size = volume.sizeCount.xyz;
    if (index >= size.x * size.y * size.z) return;
    uint3 xyz = uint3(index % size.x, (index / size.x) % size.y, index / (size.x * size.y));
    float4 values = float4(accum[index]) / 512.0f;
    // Limit extreme densities while keeping color premultiplied for trilinear sampling.
    float weight = min(values.x, 128.0f);
    density.write(half4(float4(values.yzw * (weight / max(values.x, 0.001f)), weight)), xyz);
}

struct ScreenVertex {
    float4 position [[position]];
    float2 ndc;
};

vertex ScreenVertex fullScreen(uint index [[vertex_id]]) {
    float2 p = index == 0 ? float2(-1, -1) : index == 1 ? float2(3, -1) : float2(-1, 3);
    return {float4(p, 0, 1), p};
}

fragment float4 movieFrame(ScreenVertex pixel [[stage_in]],
                           constant float2& fit [[buffer(0)]],
                           texture2d<float> source [[texture(0)]]) {
    constexpr sampler screen(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 ndc = pixel.ndc * fit;
    if (any(abs(ndc) > 1)) return float4(0, 0, 0, 1);
    return source.sample(screen, float2(ndc.x, -ndc.y) * 0.5f + 0.5f);
}

float starHash(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031f, 0.1099f, 0.1379f));
    q += dot(q, q.yzx + 33.33f);
    return fract((q.x + q.y) * q.z);
}

float stars(float2 coordinates, float frequency, float threshold, float radius) {
    float2 tile = coordinates * frequency;
    float2 id = floor(tile);
    float seed = starHash(id);
    float2 center = 0.22f + 0.56f * float2(starHash(id + 3.0f), starHash(id + 17.0f));
    float distance = length(fract(tile) - center);
    float coverage = 1.0f - smoothstep(radius * 0.45f, radius + max(fwidth(tile.x), fwidth(tile.y)) * 0.5f, distance);
    return (seed > threshold ? coverage * (0.30f + 0.70f * starHash(id + 8.0f)) : 0.0f);
}

fragment float4 spaceBackdrop(ScreenVertex pixel [[stage_in]], constant float& aspect [[buffer(0)]],
                               constant Uniforms& view [[buffer(1)]]) {
    const float spread = tan(M_PI_F * 21.0f / 180.0f);
    float3 ray = normalize(-view.back.xyz + spread * (pixel.ndc.x * aspect * view.right.xyz + pixel.ndc.y * view.up.xyz));
    float2 uv = float2(atan2(ray.z, ray.x) / (2.0f * M_PI_F), asin(clamp(ray.y, -1.0f, 1.0f)) / M_PI_F);
    float band = exp(-16.0f * abs(dot(ray, normalize(float3(0.37f, 0.88f, -0.28f)))));
    float cloud = 0.58f + 0.25f * sin(dot(ray, float3(12.0f, 4.0f, 18.0f))) +
                          0.17f * sin(dot(ray, float3(-35.0f, 23.0f, 19.0f)));
    float3 color = float3(0.009f, 0.012f, 0.026f) + band * cloud * float3(0.045f, 0.035f, 0.081f);
    color += stars(uv, 580.0f, 0.984f, 0.044f) * float3(0.62f, 0.74f, 0.98f);
    color += stars(uv + 0.3f, 247.0f, 0.991f, 0.047f) * float3(1.0f, 0.86f, 0.70f);
    return float4(saturate(color), 1);
}

struct LiquidSurface {
    float4 color [[color(0)]];
    float depth [[depth(any)]];
};

fragment LiquidSurface liquidSurface(ScreenVertex pixel [[stage_in]],
                                     constant Uniforms& view [[buffer(1)]],
                                     constant LiquidUniforms& volume [[buffer(3)]],
                                     texture3d<half> density [[texture(1)]]) {
    constexpr sampler fieldSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    const float3 direction = normalize(volume.rayForward.xyz + pixel.ndc.x * volume.rayRight.xyz +
                                        pixel.ndc.y * volume.rayUp.xyz);
    const float3 eye = volume.eyeSupport.xyz;
    const float3 origin = volume.originCell.xyz;
    const float cell = volume.originCell.w;
    const float3 extent = float3(volume.sizeCount.xyz) * cell;
    const float3 ray = select(select(float3(-1e-6f), float3(1e-6f), direction >= 0),
                              direction, abs(direction) >= 1e-6f);
    const float3 a = (origin - eye) / ray;
    const float3 b = (origin + extent - eye) / ray;
    const float3 entry = min(a, b), leave = max(a, b);
    float start = max(max(entry.x, max(entry.y, entry.z)), 0.025f);
    float end = min(leave.x, min(leave.y, leave.z));
    if (start >= end) discard_fragment();

    const float iso = surfaceDensity;
    const float step = cell * 0.68f;
    const float3 delta = direction / extent;
    const float3 uv0 = (eye - origin) / extent;
    for (uint sample = 0; sample < 496; ++sample) {
        float t = start + float(sample) * step;
        if (t > end) break;
        float3 uv = uv0 + t * delta;
        float4 hit = float4(density.sample(fieldSampler, uv));
        if (hit.w < iso) continue;
        float lo = max(start, t - step), hi = t;
        for (uint i = 0; i < 4; ++i) {
            float mid = (lo + hi) * 0.5f;
            if (density.sample(fieldSampler, uv0 + mid * delta).w < iso) lo = mid;
            else hi = mid;
        }
        uv = uv0 + hi * delta;
        hit = float4(density.sample(fieldSampler, uv));
        const float3 d = 1.4f / float3(volume.sizeCount.xyz);
        float3 gradient = float3(
            density.sample(fieldSampler, uv - float3(d.x, 0, 0)).w - density.sample(fieldSampler, uv + float3(d.x, 0, 0)).w,
            density.sample(fieldSampler, uv - float3(0, d.y, 0)).w - density.sample(fieldSampler, uv + float3(0, d.y, 0)).w,
            density.sample(fieldSampler, uv - float3(0, 0, d.z)).w - density.sample(fieldSampler, uv + float3(0, 0, d.z)).w
        );
        float3 normal = dot(gradient, gradient) > 1e-8f ? normalize(gradient) : -direction;
        float3 light = normalize(float3(-0.45f, 0.8f, 0.55f));
        float facing = saturate(dot(normal, -direction));
        float diffuse = saturate(dot(normal, light));
        float specular = pow(saturate(dot(reflect(-light, normal), -direction)), 26.0f);
        float rim = pow(1.0f - facing, 3.0f);
        float3 color = hit.xyz / max(hit.w, 0.001f);
        color = color * (0.33f + 0.67f * diffuse) + float3(0.10f, 0.18f, 0.25f) * rim + 0.40f * specular;
        float4 clip = view.viewProjection * float4(eye + hi * direction, 1);
        return {float4(saturate(color), 1), saturate(clip.z / clip.w)};
    }
    discard_fragment();
    return {float4(0), 1};
}
