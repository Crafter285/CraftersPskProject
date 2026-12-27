shader_type spatial;

uniform float speed = 1.0;
uniform float thickness = 0.2;
uniform float glow_intensity = 4.0;
uniform vec3 glow_color = vec3(0.0, 0.7, 1.5);
uniform float flow_direction = -1.0;
uniform float spiral_density = 10.0;
uniform float power_on = 1.0;

void fragment() {
    vec2 uv = UV;

    float angle = atan(uv.y - 0.5, uv.x - 0.5);

    float spiral = mod(angle + TIME * speed * flow_direction, 6.283);

    float glow = smoothstep(0.5 - thickness, 0.5 + thickness, sin(spiral * spiral_density));

    glow *= smoothstep(0.0, 1.0, power_on);

    vec3 base_color = vec3(0.0);

    vec3 final_color = base_color + glow * glow_color * glow_intensity;

    ALBEDO = final_color;
    EMISSION = glow * glow_color * glow_intensity;
}
