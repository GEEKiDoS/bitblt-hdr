Texture2D<float4> src : register(t0);
RWTexture2D<float4> dest : register(u0);

cbuffer data : register(b0)
{
	float white_level;
	uint is_hdr;
	float3x3 transform;

	// x: tone map shoulder start (linear, SDR white = 1.0)
	// y: tone map shoulder span (1.0 - knee)
	// z: display MaxLuminance in nits
	// w: display MaxFullFrameLuminance in nits
	float4 tone_parameters;
}

float3 linear_to_srgb(float3 x)
{
	x = saturate(x);
	float3 lo = 12.92 * x;
	float3 hi = 1.055 * pow(x, 1.0 / 2.4) - 0.055;
	float3 threshold = float3(0.00313066844250063, 0.00313066844250063, 0.00313066844250063);
	return lerp(lo, hi, step(threshold, x));
}

// Global monotonic C1 shoulder:
//   f(x) = x                                      x <= knee
//   f(x) = knee + span * (1 - exp(-(x - knee) / span))  x > knee
// With span = 1 - knee, f(knee) = knee, f'(knee) = 1, and f(inf) = 1.
float3 tonemap_shoulder(float3 x, float knee, float span)
{
	float3 knee3 = float3(knee, knee, knee);
	float3 span3 = float3(span, span, span);
	float3 above = max(x - knee3, float3(0.0, 0.0, 0.0));
	float3 compressed = knee3 + span3 * (1.0 - exp(-above / span3));
	return lerp(x, compressed, step(knee3, x));
}

uint2 calc_dest_pos(float2 src, uint width, uint height)
{
    float2x2 rotation =
    {
        transform._11, transform._12,
        transform._21, transform._22,
    };

    float2 center = float2(width, height) / 2.0;
    float2 src_center = src + float2(0.5, 0.5);

    float2 transformed = mul(float3(src_center - center, 1), transform).xy;
    float2 rotated_zero = mul(-center, rotation);

    transformed += abs(rotated_zero);
    transformed -= float2(0.5, 0.5);

    return uint2(round(transformed));
}

[numthreads(16, 16, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	uint width, height;
	src.GetDimensions(width, height);

	if (tid.x > width || tid.y > height)
	{
		return;
	}

	uint2 src_pos = tid.xy;
	uint2 dest_pos = calc_dest_pos(src_pos, width, height);

	float3 src_color = src[src_pos].rgb;

	if (is_hdr == 0)
	{
		dest[dest_pos] = float4(src_color, 1.0);
		return;
	}

	// DuplicateOutput1's FP16 desktop surface is DWM's CCCS: linear scRGB
	// with 1.0 == 80 nits. Normalize so SDR white becomes 1.0.
	const float sdr_white_nits = max(white_level, 80.0);
	const float sdr_white_scale = sdr_white_nits / 80.0;
	float3 linear_color = max(src_color, float3(0.0, 0.0, 0.0)) / sdr_white_scale;

	const float knee = saturate(tone_parameters.x);
	const float span = max(tone_parameters.y, 1e-5);

	if (knee < 1.0)
	{
		linear_color = tonemap_shoulder(linear_color, knee, span);
	}

	// Tone mapping happens in linear light; sRGB encoding comes last.
	float3 srgb_color = linear_to_srgb(linear_color);
	dest[dest_pos] = float4(srgb_color, 1.0);
}
