/// Compiled once, off the main thread. The texture stores ambient occlusion,
/// so even the two-device overview needs no shadow map or tracing passes.
enum StudioShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Vertex {
        packed_short3 position;
        packed_short3 normal;
        uchar4 attributes;  // material, switch, two reserved bytes
        packed_ushort2 uv;
    };
    struct Frame {
        float4x4 rotation;
        float4 projection;
        float4 paint;
        float4 options;   // eye distance, dark appearance, occluded pass, inactive
    };
    struct Pixel {
        float4 position [[position]];
        float3 eyePosition;
        float3 normal;
        float2 uv;
        float press;
        uint material [[flat]];
        uint button [[flat]];
    };
    vertex Pixel modelVertex(uint id [[vertex_id]],
                             const device Vertex *mesh [[buffer(0)]],
                             constant Frame &f [[buffer(1)]],
                             constant float4x4 *motion [[buffer(2)]]) {
        Vertex v = mesh[id];
        float4 p = float4(float3(v.position) * 0.01, 1);
        float4 n = float4(float3(v.normal) / 32767.0, 0);
        Pixel out;
        out.button = v.attributes.y;
        out.press = 0;
        if (out.button < 10) {
            float4x4 m = motion[out.button];
            out.press = m[3].w;
            m[3].w = 1;
            p = m * p;
            n = m * n;
        }
        float3 vpos = (f.rotation * p).xyz;
        float w = 1 - vpos.z / f.options.x;
        out.position = float4(vpos.xy * f.projection.xy + f.projection.zw * w, 0.5*w - vpos.z / 440, w);
        out.eyePosition = vpos;
        out.normal = (f.rotation * n).xyz;
        out.material = v.attributes.x;
        out.uv = float2(v.uv) / 65535.;
        out.uv.y = 1. - out.uv.y;
        return out;
    }

    // Long soft reflections reveal the moulded ribs and rounded edges.
    float strip(float3 r, float3 aim, float3 across, float2 extent, float blur) {
        float ahead = dot(aim, r);
        across = normalize(across - dot(aim, across)*aim);
        float2 uv = abs(float2(dot(r, across), dot(r, cross(aim, across)))) / max(.01, ahead);
        float2 a = 1.0 - smoothstep(extent - blur, extent + blur, uv);
        return a.x * a.y * smoothstep(.02, .3, ahead);
    }

    float3 silk(float3 r, float rough) {
        float wash = .03 + rough * rough * 2.2;
        float key = strip(r, normalize(float3(-.7, .83, .69)), float3(1,0,0), float2(.76,.26), wash);
        float rim = strip(r, normalize(float3(.8,.31,-.42)), float3(0,1,0), float2(.97,.17), wash);
        float top = strip(r, normalize(float3(.08,1,-.55)), float3(1,0,0), float2(2.1,.31), wash);
        float fill = strip(r, normalize(float3(-1,-.05,.05)), float3(0,1,0), float2(.76,.1), wash);
        float3 light = key * float3(10,9.8,9.5) + rim * float3(7.6,8.5,9.5)
                     + top * float3(7.2,7.8,8.2) + fill * float3(3.1,3.3,3.9);
        return light / (1 + rough * 3.2) + .07 + .58 * smoothstep(.3,1.,-r.z);
    }

    fragment float4 modelPixel(Pixel p [[stage_in]], constant Frame &f [[buffer(1)]],
                               texture2d<float> ao [[texture(0)]]) {
        // Cyan stands out against yellow and orange shell options.
        bool amberShell = f.paint.r > .8 && f.paint.g > .2;
        // A hidden switch is visible through the housing as a
        // striped silhouette, distinct from a directly visible press.
        if (f.options.z > .5) {
            if (fract((p.position.x + p.position.y) / 8.0) < .46) discard_fragment();
            return amberShell ? float4(.16,.95,1.,1.) : float4(1.,.85,.36,1.);
        }
        constexpr sampler soft(coord::normalized, address::clamp_to_edge,
                               filter::linear, mip_filter::linear, lod_clamp(0.0, 2.0));
        float ambient = .14 + .86 * ao.sample(soft, p.uv).r;
        float3 n = normalize(p.normal);
        float3 eye = normalize(float3(0,0,f.options.x) - p.eyePosition);
        float facing = saturate(dot(n, eye));
        float rough = .335;
        float3 base = f.paint.rgb;
        float metal = 0;
        switch (p.material) {
            case 1: base *= .58; rough = .46; break;
            case 2: base = float3(.012,.013,.017); rough = .31; break;
            case 3: base = float3(1.,.088,.002); rough = .24; break;
            case 4: base = float3(.004,.005,.009); rough = .55; break;
            case 5: base = float3(.08,.084,.102); rough = .22; metal = .65; break;
            case 6: base = float3(.009,.016,.031); rough = .075; metal = .4; break;
            case 7: base = float3(.48,.69,.83); rough = .08; break;
            case 8: base = float3(.093,.102,.13); rough = .39; break;
            case 9: base *= 1.12; break;
        }

        // Filter the narrow highlights when several bevels land on a pixel.
        rough = min(.65, rough + .17 * length(fwidth(n)));
        float3 r = reflect(-eye, n);
        float3 key = normalize(float3(-.58,.84,.74));
        float front = saturate(.8 * dot(n,key) + .2);
        float back = saturate(dot(n, normalize(float3(.77,.33,-.4))));
        float3 irradiance = float3(.285,.307,.37) + .118*n.y + front * float3(.84,.81,.77)
                          + back * float3(.16,.19,.24);
        float3 fresnel = mix(float3(.038),base,metal);
        fresnel += (1-fresnel) * powr(1-facing, 5.) * (.72 - rough*.4);
        // A broad overhead bounce light falls off towards the lower grip.
        float height = saturate(.52 + (p.eyePosition.y - p.eyePosition.x * .21) / 190.);
        irradiance *= .85 + .39 * height;
        float3 diffuse = irradiance * base * (1-fresnel) * (1-metal);
        float3 colour = diffuse * ambient + silk(r,rough) * fresnel * powr(ambient,1.6);
        float glaze = strip(r, normalize(float3(.64,.24,.94)), float3(1,-.21,0), float2(.9,.31), .49);
        colour += .023 * glaze * (.3 + .7*height) * ambient;
        colour += base * .15 * powr(1-facing, 2.) * f.options.y;

        // Warm light and physical travel are paired with a textual readout.
        float pressed = smoothstep(.02,.94,p.press);
        float3 accent = amberShell ? float3(.006,.86,1.) : float3(1.0,.485,.014);
        float3 lit = accent * (irradiance*.76 + .49) * (.24 + .76 * ambient);
        lit += mix(accent, float3(1), .25) * .73 * powr(1-facing, 2.);
        colour = mix(colour, lit, pressed * .95);
        colour = select(colour, .68 + .32*(1-exp((.68-colour)/.32)), colour > .68);
        if (f.options.w > .5) {
            // Include the orange lens ring, screws and glass in the same
            // neutral finish. Retain enough detail to recognise the model.
            float grey = dot(colour, float3(.213, .715, .072));
            colour = float3(mix(.10 + grey * .67, .043 + grey * .45, f.options.y));
        }
        return float4(colour,1);
    }
    """
}
