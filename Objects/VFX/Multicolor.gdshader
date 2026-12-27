shader_type spatial;

uniform sampler2D color_palette : source_color;
uniform sampler2D roughness_map;
uniform float color_index_x : hint_range(0.0, 1.0) = 0.0;
uniform float color_index_y : hint_range(0.0, 1.0) = 0.0;

uniform sampler2D albedo_texture : source_color;
uniform sampler2D ormk_texture;

void fragment() {
    vec4 palette_color = texture(color_palette, vec2(color_index_x, color_index_y));

    vec4 albedo = texture(albedo_texture, UV);

    vec4 ormk = texture(ormk_texture, UV);
    float occlusion = ormk.r;
    float roughness = ormk.g;
    float metallic  = ormk.b;

    vec3 final_color = mix(albedo.rgb, palette_color.rgb, ormk.a);

    float multi_roughness = texture(roughness_map, UV).r;
    float final_roughness = mix(roughness, multi_roughness, ormk.a);

    ALBEDO = final_color * occlusion;
    ROUGHNESS = final_roughness;
    METALLIC = metallic;
    AO = occlusion;
    AO_LIGHT_AFFECT = 1.0;
}
