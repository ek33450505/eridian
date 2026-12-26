#include <metal_raytracing>
#include <metal_stdlib>
using namespace metal;
using namespace raytracing;

// Path traces Rocky on a soft patch of ground. Everything outside him and his shadow stays transparent.
// The structs here match the ones in Tracer.swift and Asset.swift.

struct PackedVertex {
  packed_ushort3 position;  // in the mesh's box; the instance transform scales it up
  packed_char2 normal;      // octahedral
  packed_ushort2 uv;        // in the mesh's range
  packed_uchar4 masks;      // crack, mineral, ochre, dust
};

struct Instance {
  float4x4 transform;
  float3x3 rotation;
  uint firstVertex, firstIndex, material, isGraded;  // isGraded: see Tracer.swift
  float4 gain;     // rgb gain, saturation
  float4 uvRange;  // low, size
};

struct Uniforms {
  float4 eye, right, up, forward;
  float4 keyDirection, keyColor;
  float focalLength, aperture, focusDistance;
  uint frame, samples, width, height;
};

// What `trace` leaves for `resolve`: averages over the samples of a pixel.
struct TracedPixel {
  half4 light;       // rgb, multiplied by coverage; coverage
  half4 surface;     // the colour and the coverage it would have in even light
  half4 normal;      // xyz, distance from the camera
  float variance;    // of the light's average brightness
  float floorLight;  // how much brighter it would be on a white floor
};

using SceneIntersector = intersector<triangle_data, instancing>;

struct Scene {
  constant Uniforms &uniforms;
  instance_acceleration_structure stones;
  const device PackedVertex *vertices;
  const device ushort *indices;
  const device Instance *instances;
  texture2d_array<float> colors;   // rgb, roughness in alpha
  texture2d_array<float> normals;
};

constant float pi = 3.14159265;
constant float rayStart = 0.0005;
constant int maxBounces = 4;
constant float3 rockyColor = float3(0.215, 0.168, 0.122);
constant float3 freshCopperColor = float3(0.040, 0.120, 0.085);  // thin, close to the bare stone
constant float3 oldCopperColor = float3(0.085, 0.290, 0.215);
constant float3 brightnessWeights = float3(0.3, 0.6, 0.1);
constant float3 outlineColor = float3(2.6, 3.2, 3.9);
constant float3 groundColor = float3(0.135, 0.108, 0.085);
// The soft light of the surroundings on a loose stone where the key light does not reach it. It is neutral and has no
// strip light, unlike `environment`: that would give a dark stone a blue, wet rim.
constant float shadeLight = 0.70;
// The same for the top of his body where another stone keeps the key light off: the arm that lifts a stone onto his
// back, or that stone. Without it such a shadow is as black as a dark terminal, and a piece of him seems to be missing.
// It is warm, because the outline light alone would tint the shadow blue.
constant float3 bodyShadeLight = float3(0.56, 0.48, 0.39);
// How much of it comes without asking whether the way to the sky is free. More flattens the shadow, less makes it noisy.
constant float evenShare = 0.6;
// How bright a white floor is in the open, and how much of it his own stones get.
constant float whiteFloor = 0.9;
constant float bodyFloorShare = 0.08;

// MARK: Random numbers

static uint scramble(uint x) {
  x ^= x >> 16;
  x *= 0x7feb352d;
  x ^= x >> 15;
  x *= 0x846ca68b;
  return x ^ (x >> 16);
}

// Shuffles a number so that every power-of-two block stays together (Burley, "Practical Hash-based Owen
// Scrambling", 2020). Works on reversed bits.
static uint owenHash(uint reversed, uint seed) {
  uint x = reversed + seed;
  x ^= x * 0x6c50b47cu;
  x ^= x * 0xb82f1e52u;
  x ^= x * 0xc7afe638u;
  x ^= x * 0x8d22f6e6u;
  return x;
}

// Points from a scrambled Sobol sequence. Any number of them covers the square evenly, so a few samples look
// like many random ones, and the number can change from frame to frame. Every pixel, frame and use has its
// own scrambling.
struct Random {
  uint seed;
  uint sample;
  uint use;

  float2 next2() {
    uint key = scramble(seed + use++ * 0x9e3779b9u);
    uint index = reverse_bits(owenHash(reverse_bits(sample), key)) & 1023;
    uint y = 0;
    for (uint bit = 0x80000000u, rest = index; rest != 0; rest >>= 1, bit ^= bit >> 1) {
      if (rest & 1) y ^= bit;
    }
    uint2 bits(
        reverse_bits(owenHash(index, key * 0x2c1b3c6du)),
        reverse_bits(owenHash(reverse_bits(y), key * 0x297a2d39u)));
    return float2(bits >> 8) / 16777216.0;
  }

  float next() { return next2().x; }
};

static float3x3 basisAround(float3 n) {
  float s = n.z >= 0 ? 1 : -1;
  float a = -1 / (s + n.z);
  float b = n.x * n.y * a;
  return float3x3(
      float3(1 + s * n.x * n.x * a, s * b, -s * n.x), float3(b, s + n.y * n.y * a, -n.y), n);
}

static float3 cosineDirection(float3 n, float2 u) {
  float r = sqrt(u.x);
  float angle = 2 * pi * u.y;
  return basisAround(n) * float3(r * cos(angle), r * sin(angle), sqrt(max(0.f, 1 - u.x)));
}

// MARK: Light

// A photographer's set: a cool overhead sky, a warm low fill, and one strip light behind for the rim.
static float3 environment(float3 d, constant Uniforms &u) {
  float up = d.y * 0.5 + 0.5;
  float3 sky = mix(float3(0.10, 0.085, 0.07), float3(0.34, 0.42, 0.56), smoothstep(0.35, 1.0, up));
  float3 rim = normalize(u.right.xyz * 0.75 + float3(0, 0.55, 0) + u.forward.xyz * 0.75);
  float3 fill = normalize(-u.right.xyz * 0.95 + float3(0, 0.25, 0) - u.forward.xyz * 0.2);
  return sky * 0.85
      + float3(0.75, 0.88, 1.1) * 7.0 * smoothstep(0.93, 0.975, dot(d, rim))
      + float3(1.0, 0.72, 0.48) * 0.55 * smoothstep(0.75, 0.97, dot(d, fill));
}

// The key light is a small disc, which softens the edges of shadows.
static float3 keyLightDirection(constant Uniforms &u, float2 x) {
  float r = 0.085 * sqrt(x.x);
  float angle = 2 * pi * x.y;
  float3 key = u.keyDirection.xyz;
  return normalize(key + basisAround(key) * float3(cos(angle) * r, sin(angle) * r, 0));
}

// A faint, cool light from low behind, on either side. It draws the outline of the far legs and the feet, which
// would drown in the shadow. Only what the camera sees directly gets it.
static float3 outlineLightDirection(float3 view, float2 x) {
  float3 away = normalize(float3(-view.x, 0, -view.z));
  float3 right = float3(away.z, 0, -away.x);
  float side = x.x < 0.5 ? -0.75 : 0.75;
  return normalize(away * 0.80 + right * side + float3(0, 0.22 + 0.25 * x.y, 0));
}

static bool isOpen(thread const Scene &scene, float3 origin, float3 direction) {
  SceneIntersector shadow;
  shadow.assume_geometry_type(geometry_type::triangle);
  shadow.force_opacity(forced_opacity::opaque);
  shadow.accept_any_intersection(true);
  return shadow.intersect(ray(origin, direction, rayStart, 20), scene.stones).type
      == intersection_type::none;
}

// How far another stone keeps the light off: 1 where its shadow falls from some way off, 0 in the open and where the
// two touch. A crack lies in the shadow of its own stone and gets 0 too, so it stays black.
static float shadeOfAnother(thread const Scene &scene, uint instance, float3 origin, float3 direction) {
  SceneIntersector nearest;
  nearest.assume_geometry_type(geometry_type::triangle);
  nearest.force_opacity(forced_opacity::opaque);
  auto hit = nearest.intersect(ray(origin, direction, rayStart, 20), scene.stones);
  if (hit.type == intersection_type::none || hit.instance_id == instance) return 0;
  return smoothstep(0.03, 0.12, hit.distance);
}

// MARK: Stone surfaces

struct Surface {
  float3 normal;      // with the texture's bumps
  float3 faceNormal;  // of the triangle
  float3 albedo;
  float roughness;
};

static float3 unpackNormal(packed_char2 packed) {
  float2 p = max(float2(packed[0], packed[1]) / 127.0, -1.0);
  float z = 1 - abs(p.x) - abs(p.y);
  if (z < 0) p = (1 - abs(p.yx)) * select(float2(-1), float2(1), p >= 0);
  return normalize(float3(p, z));
}

// Pulls every scan toward one family of colours, then paints cracks and stains over it.
static float3 stoneAlbedo(float3 texel, const device Instance &stone, float4 masks) {
  float3 albedo = texel * texel * stone.gain.rgb;
  float luminance = dot(albedo, brightnessWeights);
  albedo = mix(float3(luminance), albedo, stone.gain.a);
  if (stone.isGraded) {
    float crack = masks.x, mineral = masks.y, ochre = masks.z, dust = masks.w;
    albedo = mix(albedo, rockyColor * (luminance / 0.20), 0.60);
    albedo *= pow(max(luminance, 0.004) / 0.20, -0.25);
    albedo = mix(albedo, albedo * float3(1.5, 1.05, 0.42), ochre);
    albedo = mix(albedo, albedo * 1.5 + 0.02, 0.35 * dust);
    // The crust holds on longest in the dark pits of the texture, and is palest where it is thickest.
    float crust = smoothstep(0.10, 0.85, mineral + 0.9 * (0.16 - luminance));
    float3 copper = mix(freshCopperColor, oldCopperColor, crust * (0.55 + 0.45 * dust));
    albedo = mix(albedo, copper * (0.40 + luminance * 2.8), 0.85 * crust);
    albedo *= mix(1.0, 0.13, crack);
  } else {
    // Loose stones have no stains. On them this mask tells where the stone is freshly cut, which is paler.
    albedo = mix(albedo, albedo * 2.1 + 0.03, masks.y);
  }
  return clamp(albedo, 0.0, 0.85);
}

// `footprint` is how wide one pixel's cone is where the ray lands. It picks the texture's mip level.
static Surface surfaceAt(
    thread const Scene &scene, uint instance, uint primitive, float2 barycentric, float3 direction,
    float footprint) {
  const device Instance &stone = scene.instances[instance];
  const device ushort *corner = scene.indices + stone.firstIndex + primitive * 3;
  const device PackedVertex &v0 = scene.vertices[stone.firstVertex + corner[0]];
  const device PackedVertex &v1 = scene.vertices[stone.firstVertex + corner[1]];
  const device PackedVertex &v2 = scene.vertices[stone.firstVertex + corner[2]];
  float3 weight(1 - barycentric.x - barycentric.y, barycentric);

  constexpr float unit = 1.0 / 65535.0;
  float2 uv0 = float2(ushort2(v0.uv)) * unit * stone.uvRange.zw;
  float2 uv1 = float2(ushort2(v1.uv)) * unit * stone.uvRange.zw;
  float2 uv2 = float2(ushort2(v2.uv)) * unit * stone.uvRange.zw;
  float2 uv = stone.uvRange.xy + uv0 * weight.x + uv1 * weight.y + uv2 * weight.z;
  float2 du1 = uv1 - uv0, du2 = uv2 - uv0;
  float uvArea = du1.x * du2.y - du1.y * du2.x;

  float3 p0 = float3(ushort3(v0.position)) * unit;
  float3 edge1 = (stone.transform * float4(float3(ushort3(v1.position)) * unit - p0, 0)).xyz;
  float3 edge2 = (stone.transform * float4(float3(ushort3(v2.position)) * unit - p0, 0)).xyz;
  float3 areaVector = cross(edge1, edge2);
  float area = length(areaVector);

  float3 normal = normalize(
      stone.rotation
      * (unpackNormal(v0.normal) * weight.x + unpackNormal(v1.normal) * weight.y
         + unpackNormal(v2.normal) * weight.z));
  Surface surface;
  surface.faceNormal = areaVector / max(area, 1e-20f);
  if (dot(surface.faceNormal, normal) < 0) surface.faceNormal = -surface.faceNormal;

  constexpr sampler smooth(filter::linear, mip_filter::linear, address::repeat);
  float size = scene.colors.get_width();
  float lod = 0.5 * log2(max(1e-9, abs(uvArea) * size * size / max(1e-12, area))) + log2(footprint);
  auto mip = level(max(0.f, lod));
  float4 texel = scene.colors.sample(smooth, uv, stone.material, mip);
  float3 bump = scene.normals.sample(smooth, uv, stone.material, mip).rgb * 2 - 1;

  float4 masks = (float4(uchar4(v0.masks)) * weight.x + float4(uchar4(v1.masks)) * weight.y
                  + float4(uchar4(v2.masks)) * weight.z) / 255.0;
  surface.albedo = stoneAlbedo(texel.rgb, stone, masks);
  surface.roughness = max(0.25f, texel.a * texel.a);

  surface.normal = normal;
  // The chisel leaves a fresh cut smoother than the weathered skin.
  bump.xy *= stone.isGraded ? 1.25 : 1.25 - 0.75 * masks.y;
  if (abs(uvArea) > 1e-12) {
    float3 tangent = (edge1 * du2.y - edge2 * du1.y) / uvArea;
    tangent = normalize(tangent - normal * dot(normal, tangent));
    float3 bitangent = cross(normal, tangent);
    if (dot(bitangent, (edge2 * du1.x - edge1 * du2.x) / uvArea) < 0) bitangent = -bitangent;
    float3 bumped =
        normalize(tangent * bump.x - bitangent * bump.y + normal * max(0.2f, bump.z));
    // A bump that turns away from the viewer would go black.
    if (dot(bumped, -direction) > 0.02) surface.normal = bumped;
  }
  return surface;
}

static float fresnel(float cosine) { return 0.04 + 0.96 * pow(1 - max(0.f, cosine), 5.0); }

static float3 directLight(
    thread const Scene &scene, thread const Surface &surface, float3 position, float3 view,
    float3 light, float3 color) {
  float nl = dot(surface.normal, light);
  if (nl <= 0 || dot(surface.faceNormal, light) <= 0 || !isOpen(scene, position, light)) return 0;
  float a = surface.roughness;
  float3 halfway = normalize(view + light);
  float nv = max(0.05f, dot(surface.normal, view));
  float nh = max(0.f, dot(surface.normal, halfway));
  float spread = nh * nh * (a * a - 1) + 1;
  float highlight = a * a / (pi * spread * spread);
  float k = a * 0.5;
  float masking = 1 / ((nl * (1 - k) + k) * (nv * (1 - k) + k) * 4);
  return color * nl
      * (surface.albedo / pi + fresnel(dot(view, halfway)) * highlight * masking);
}

// MARK: Ground

// The light that reaches the ground, and how open it is there: 1 in the clear, 0 in full shadow.
static float3 groundLight(
    thread const Scene &scene, thread Random &random, float3 position, thread float &openness) {
  float3 origin = position + float3(0, 1e-3, 0);
  float3 key = keyLightDirection(scene.uniforms, random.next2());
  float3 sky = cosineDirection(float3(0, 1, 0), random.next2());
  float seesKey = isOpen(scene, origin, key) ? 1 : 0;
  float seesSky = isOpen(scene, origin, sky) ? 1 : 0;
  openness = 0.58 * seesKey + 0.42 * seesSky;
  return groundColor
      * (scene.uniforms.keyColor.rgb * max(0.f, key.y) * seesKey * 0.32
         + environment(sky, scene.uniforms) * seesSky);
}

// MARK: Paths

// How much of the ground shows there: it fades out towards the border of the picture, where a shadow that is cut off
// would show on a light terminal.
static float insideBorder(constant Uniforms &u, float3 position) {
  float3 seen = position - u.eye.xyz;
  float2 pixel = u.focalLength / dot(seen, u.forward.xyz) * float2(dot(seen, u.right.xyz), dot(seen, u.up.xyz));
  float2 room = float2(u.width, u.height) / 2 - abs(pixel);
  float2 fade = smoothstep(0.004f * u.width, 0.09f * u.width, room);
  return fade.x * fade.y;
}

struct Path {
  float3 origin, direction;
  float4 surface;  // of the first thing it hits, see TracedPixel
  float4 normal;
  float fill;         // how much of `shadeLight` that gets: 0 if it is no loose stone or not in the shade
  half3 skyLight;     // what the path finds where it leaves the scene; half, as a larger path costs time
  float3 light;       // already multiplied by alpha
  float floorLight;   // see TracedPixel
  float3 throughput;  // how much of the light it finds next still reaches the camera
  float distance;
  float alpha;
  int bounce;
};

// Follows a path to its next surface. Returns false when the path ends there.
static bool advancePath(thread const Scene &scene, thread Random &random, thread Path &path) {
  constant Uniforms &u = scene.uniforms;
  SceneIntersector nearest;
  nearest.assume_geometry_type(geometry_type::triangle);
  nearest.force_opacity(forced_opacity::opaque);
  float3 direction = path.direction;
  auto hit = nearest.intersect(ray(path.origin, direction, rayStart, 60), scene.stones);
  bool isStone = hit.type != intersection_type::none;
  float toGround = direction.y < -1e-4 ? -path.origin.y / direction.y : -1;

  if (toGround > rayStart && (!isStone || toGround < hit.distance)) {
    float3 position = path.origin + direction * toGround;
    float radius = length(position.xz);
    float openness;
    if (path.bounce == 0) {
      float edge = 1 - smoothstep(0.75, 2.35, radius);
      float shown = edge * edge * insideBorder(u, position);
      if (shown <= 0) return false;
      path.surface = float4(groundColor * 0.75, 1) * shown;
      path.normal = float4(0, 1, 0, toGround);
      float3 seen = groundLight(scene, random, position, openness);
      path.alpha = shown * clamp(0.20 + 0.76 * (1 - openness), 0.0, 0.96);
      path.light = seen * 0.75 * path.alpha;
      return false;
    }
    float reach = 1 - smoothstep(2.0, 5.0, radius);
    float floorShare = max(path.fill, bodyFloorShare);
    if (reach > 0) {
      path.light += path.throughput * groundLight(scene, random, position, openness) * reach;
      floorShare *= mix(1, openness, reach);
    }
    // The limit keeps a single lucky path from showing up as a bright dot on a light terminal.
    path.floorLight += min(dot(path.throughput, brightnessWeights), 0.5f) * whiteFloor * floorShare;
    return false;
  }
  if (!isStone) {
    // Only loose stones in the shade and cast shadows on top of his body get light from the sky. The rest of him and
    // what the key light reaches are balanced without it, and would turn pale and flat.
    path.light += path.throughput * float3(path.skyLight);
    return false;
  }

  path.alpha = 1;
  path.distance += hit.distance;
  float footprint = path.distance / u.focalLength * (path.bounce == 0 ? 0.7 : 6.0);
  Surface surface = surfaceAt(
      scene, hit.instance_id, hit.primitive_id, hit.triangle_barycentric_coord, direction,
      footprint);
  if (path.bounce == 0) {
    path.surface = float4(surface.albedo, 1);
    path.normal = float4(surface.normal, hit.distance);
  }
  float3 view = -direction;
  path.origin += direction * hit.distance + surface.faceNormal * 0.0008;
  float3 toKey = keyLightDirection(u, random.next2());
  float3 key = directLight(scene, surface, path.origin, view, toKey, u.keyColor.rgb);
  path.light += path.throughput * key;
  const device Instance &stone = scene.instances[hit.instance_id];
  if (path.bounce == 0 && all(key == 0)) {
    if (!stone.isGraded) {
      // Less on the sides that face away from the key light, so the stone keeps its shape.
      path.fill = 0.5 + 0.5 * dot(surface.normal, u.keyDirection.xyz);
      path.skyLight = half3(shadeLight * path.fill);
    } else if (stone.isGraded == 2) {
      // Nothing on the sides that face away from the key light or down: they are dark at all times.
      float facing = min(dot(surface.normal, toKey), dot(surface.faceNormal, toKey))
          * smoothstep(0.0, 0.5, surface.normal.y);
      if (facing > 0) {
        float3 shade = bodyShadeLight * facing * shadeOfAnother(scene, hit.instance_id, path.origin, toKey);
        path.light += path.throughput * surface.albedo * shade * evenShare;
        path.skyLight = half3(shade * (1 - evenShare));
      }
    }
  }
  // Every second sample is enough for a light this faint, so it counts double there.
  if (path.bounce == 0 && random.sample % 2 == 0) {
    path.light += path.throughput
        * directLight(
            scene, surface, path.origin, view, outlineLightDirection(view, random.next2()),
            outlineColor * 2);
  }
  if (path.bounce == maxBounces - 1) return false;

  constexpr float glossShare = 0.12;
  if (random.next() < glossShare) {
    float a = surface.roughness;
    float2 x = random.next2();
    float cosine = sqrt(max(0.f, (1 - x.x) / (1 + (a * a - 1) * x.x)));
    float sine = sqrt(max(0.f, 1 - cosine * cosine));
    float angle = 2 * pi * x.y;
    float3 halfway =
        basisAround(surface.normal) * float3(sine * cos(angle), sine * sin(angle), cosine);
    path.direction = reflect(-view, halfway);
    path.throughput *= fresnel(dot(view, halfway)) / glossShare;
  } else {
    path.direction = cosineDirection(surface.normal, random.next2());
    path.throughput *= surface.albedo / (1 - glossShare);
  }
  if (dot(path.direction, surface.faceNormal) <= 0) return false;
  if (path.bounce == 0) path.throughput = min(path.throughput, 2.0f);
  if (path.bounce > 0) {
    // Russian roulette: drops most paths that can hardly add light any more, and makes the others count
    // for them. The average stays the same.
    float strongest = max3(path.throughput.x, path.throughput.y, path.throughput.z);
    float survival = clamp(strongest * 2.5, 0.15, 1.0);
    if (random.next() >= survival) return false;
    path.throughput /= survival;
  }
  path.bounce++;
  return true;
}

// MARK: Picture

static float3 filmCurve(float3 x) {
  const float3x3 toFilm(
      float3(.59719, .076, .0284), float3(.35458, .90834, .13383), float3(.04823, .01566, .83777));
  const float3x3 fromFilm(
      float3(1.60475, -.10208, -.00327), float3(-.53108, 1.10813, -.07276),
      float3(-.07367, -.00605, 1.07602));
  float3 v = toFilm * x;
  v = (v * (v + 0.0245786) - 0.000090537) / (v * (0.983729 * v + 0.4329510) + 0.238081);
  return saturate(fromFilm * v);
}

static float3 encodeSRGB(float3 c) {
  return select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c < 0.0031308);
}

// A ray through a random point of the lens.
static Path cameraPath(constant Uniforms &u, uint2 pixel, thread Random &random) {
  float2 film = (float2(pixel) + random.next2() - 0.5 * float2(u.width, u.height)) / u.focalLength;
  float3 direction = normalize(u.forward.xyz + u.right.xyz * film.x - u.up.xyz * film.y);
  float3 focus = u.eye.xyz + direction * (u.focusDistance / dot(direction, u.forward.xyz));

  float2 x = random.next2();
  float lensRadius = u.aperture * sqrt(x.x);
  float lensAngle = 2 * pi * x.y;
  float3 origin = u.eye.xyz + u.right.xyz * (lensRadius * cos(lensAngle))
      + u.up.xyz * (lensRadius * sin(lensAngle));
  return Path{
      origin, normalize(focus - origin), float4(0), float4(0), 0, half3(0), float3(0), 0, float3(1), 0, 0, 0};
}

kernel void trace(
    uint2 pixel [[thread_position_in_grid]],
    constant Uniforms &u [[buffer(0)]],
    instance_acceleration_structure stones [[buffer(1)]],
    const device PackedVertex *vertices [[buffer(2)]],
    const device ushort *indices [[buffer(3)]],
    const device Instance *instances [[buffer(4)]],
    device TracedPixel *traced [[buffer(5)]],
    texture2d_array<float> colors [[texture(0)]],
    texture2d_array<float> normals [[texture(1)]]) {
  Scene scene{u, stones, vertices, indices, instances, colors, normals};
  uint seed = scramble(pixel.x + pixel.y * 4099u + scramble(u.frame));
  uint probes = max(8u, u.samples / 4);

  float4 light = 0, surface = 0, normal = 0;
  float squares = 0, floorLight = 0;
  uint done = 0;
  Random random{seed, 0, 0};
  Path path = cameraPath(u, pixel, random);
  // One loop over surfaces, not a loop over samples around a loop over bounces: a pixel whose path has ended
  // starts its next sample at once, instead of waiting for the longest path among its neighbours.
  while (true) {
    if (advancePath(scene, random, path)) continue;
    // The limit keeps a single lucky path from showing up as a bright dot.
    float4 seen = float4(min(path.light, 12.0f), path.alpha);
    light += seen;
    surface += path.surface;
    normal += path.normal;
    floorLight += path.floorLight;
    float brightness = dot(seen.rgb, brightnessWeights);
    squares += brightness * brightness;
    done++;
    // Most of the picture is empty. Any part of the sequence covers the whole pixel; if none of the first
    // samples hits anything, the rest would not either.
    if (done == u.samples || (done == probes && surface.a == 0)) break;
    random = Random{seed, done, 0};
    path = cameraPath(u, pixel, random);
  }

  float share = 1.0 / done;
  float mean = dot(light.rgb, brightnessWeights) * share;
  traced[pixel.y * u.width + pixel.x] = TracedPixel{
      half4(light * share), half4(surface * share), half4(normal * share),
      max(0.f, squares * share - mean * mean) * share, floorLight * share};
}

// MARK: Noise filter

// Averages a pixel with neighbours that show the same surface. It works on the light alone, with the stone's
// own colour divided out, so texture and stains stay sharp. How different a neighbour's light may be depends on
// how noisy both are: shadow edges stay, and a picture with many samples is hardly filtered at all.
//
// The terminal behind the picture is the floor he stands on, and only the picture's alpha knows how bright that is.
// So what a white floor would add to a stone becomes transparency: a white terminal adds all of it, a dark one
// next to nothing.
kernel void resolve(
    uint2 pixel [[thread_position_in_grid]],
    constant Uniforms &u [[buffer(0)]],
    const device TracedPixel *traced [[buffer(5)]],
    device uchar4 *picture [[buffer(6)]]) {
  constexpr int radius = 2;
  const device TracedPixel &center = traced[pixel.y * u.width + pixel.x];
  float4 surface = float4(center.surface);
  float4 result = 0;
  float floorLight = 0;
  if (surface.a > 0) {
    float4 unlit = max(surface, 0.002);
    float4 light = float4(center.light) / unlit;
    float brightness = dot(light.rgb, brightnessWeights);
    float scale = dot(unlit.rgb, brightnessWeights);
    float variance = center.variance / (scale * scale);
    float4 sum = light;
    floorLight = center.floorLight / scale;
    float weights = 1;
    for (int y = -radius; y <= radius; y++) {
      for (int x = -radius; x <= radius; x++) {
        int2 at = int2(pixel) + int2(x, y);
        if ((x == 0 && y == 0) || any(at < 0) || any(at >= int2(u.width, u.height))) continue;
        const device TracedPixel &other = traced[at.y * int(u.width) + at.x];
        if (other.surface.a <= 0) continue;
        float4 otherUnlit = max(float4(other.surface), 0.002);
        float4 otherLight = float4(other.light) / otherUnlit;
        float otherScale = dot(otherUnlit.rgb, brightnessWeights);
        float otherVariance = other.variance / (otherScale * otherScale);

        float3 turn = float3(center.normal.xyz) - float3(other.normal.xyz);
        float depth = center.normal.w - other.normal.w;
        float4 tint = (surface - float4(other.surface)) / (unlit + otherUnlit);
        float change = dot(otherLight.rgb, brightnessWeights) - brightness;
        float cost = 12 * dot(turn, turn) + 60 * depth * depth + 4 * dot(tint, tint)
            + 0.5 * change * change / (variance + otherVariance + 1e-6) + 0.1 * (x * x + y * y);
        float weight = exp(-cost);
        sum += otherLight * weight;
        floorLight += other.floorLight / otherScale * weight;
        weights += weight;
      }
    }
    result = sum / weights;
    // Where no light gets, a trace of it: a black limb looks like a hole on a dark terminal.
    float shade = exp(-dot(result.rgb, brightnessWeights) / 0.10);
    result.rgb += 0.05 * shade;
    result *= surface;
    floorLight *= scale / weights;
  }

  float3 color = 0;
  if (result.a > 0.002) {
    float3 onBlack = encodeSRGB(filmCurve(result.rgb / result.a * 1.35));
    float3 onWhite = encodeSRGB(filmCurve((result.rgb + floorLight) / result.a * 1.35));
    float added = saturate(dot(onWhite - onBlack, brightnessWeights));
    color = saturate(onBlack / (1 - added));
    result.a *= 1 - added;
  }
  picture[pixel.y * u.width + pixel.x] =
      uchar4(uchar3(color * 255 + 0.5), uchar(saturate(result.a) * 255 + 0.5));
}
