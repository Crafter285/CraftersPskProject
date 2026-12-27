shader_type canvas_item;

uniform sampler2D existing_screen_texture: hint_screen_texture, filter_linear_mipmap;

uniform float frequency = 60.0;
uniform float amplitude = 0.003;

uniform float radial_frequency = 5.0;
uniform float radial_amount = 0.005;

uniform float rotation_frequency = 2.0;
uniform float rotation_amount = 0.03;

uniform float color_distortion_amount = 0.005;
uniform float chromatic_aberration_amount = 0.01;

void fragment() {
    vec2 new_uv = SCREEN_UV;

    new_uv.x += sin(new_uv.y * frequency + TIME) * amplitude;

    vec2 center = vec2(0.5, 0.5);
    vec2 offset = new_uv - center;
    float dist = length(offset);
    float radial_offset = sin(dist * radial_frequency - TIME) * radial_amount;
    new_uv += normalize(offset) * radial_offset;

    float angle = sin(dist * rotation_frequency + TIME) * rotation_amount;
    mat2 rotation_matrix = mat2(
        vec2(cos(angle), sin(angle)),
        vec2(-sin(angle), cos(angle))
    );
    new_uv = center + rotation_matrix * (new_uv - center);

    vec3 color_shifted;
    color_shifted.r = textureLod(existing_screen_texture, new_uv + vec2(color_distortion_amount, 0.0), 0.0).r;
    color_shifted.g = textureLod(existing_screen_texture, new_uv + vec2(0.0, color_distortion_amount), 0.0).g;
    color_shifted.b = textureLod(existing_screen_texture, new_uv - vec2(color_distortion_amount, color_distortion_amount), 0.0).b;

    vec3 chromatic_aberration = vec3(0.0);
    chromatic_aberration.r = textureLod(existing_screen_texture, new_uv + vec2(chromatic_aberration_amount, 0.0), 0.0).r;
    chromatic_aberration.g = textureLod(existing_screen_texture, new_uv, 0.0).g;
    chromatic_aberration.b = textureLod(existing_screen_texture, new_uv - vec2(chromatic_aberration_amount, 0.0), 0.0).b;

    vec3 final_color = color_shifted + chromatic_aberration;

    COLOR.rgb = final_color;
}
