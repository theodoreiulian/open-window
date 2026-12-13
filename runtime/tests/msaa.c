/* Open Window MSAA regression probe, MIT licensed. */
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11_2.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(expr) do { HRESULT hr_ = (expr); if (FAILED(hr_)) { \
    fprintf(stderr, "%s failed: %08lx at %d\n", #expr, (unsigned long)hr_, __LINE__); return 1; } } while (0)
#define REQUIRE(expr) do { if (!(expr)) { fprintf(stderr, "%s at %d\n", #expr, __LINE__); return 1; } } while (0)

int main(int argc, char **argv)
{
    REQUIRE(argc == 2);
    int clamped = atoi(argv[1]);
    HMODULE dll = LoadLibraryA("d3d11.dll");
    REQUIRE(dll);
    PFN_D3D11_CREATE_DEVICE create = (void *)GetProcAddress(dll, "D3D11CreateDevice");
    REQUIRE(create);
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    ID3D11Device2 *device2 = NULL;
    CHECK(create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0,
                 D3D11_SDK_VERSION, &device, NULL, &context));
    CHECK(ID3D11Device_QueryInterface(device, &IID_ID3D11Device2, (void **)&device2));
    /* A fullscreen triangle also checks that the pipeline takes its sample
       count from the physical Metal texture, rather than the requested 8x. */
    const char shader[] =
        "float4 vs(uint id:SV_VertexID):SV_Position {"
        "float2 p=float2((id<<1)&2,id&2);"
        "return float4(p*float2(2,-2)+float2(-1,1),0,1); }"
        "float4 ps():SV_Target { return float4(0.25,0.5,0.75,1); }";
    ID3DBlob *vs_code = NULL, *ps_code = NULL;
    ID3D11VertexShader *vs = NULL;
    ID3D11PixelShader *ps = NULL;
    CHECK(D3DCompile(shader, sizeof(shader), "msaa.hlsl", NULL, NULL, "vs", "vs_5_0", 0, 0, &vs_code, NULL));
    CHECK(D3DCompile(shader, sizeof(shader), "msaa.hlsl", NULL, NULL, "ps", "ps_5_0", 0, 0, &ps_code, NULL));
    CHECK(ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(vs_code),
                                          ID3D10Blob_GetBufferSize(vs_code), NULL, &vs));
    CHECK(ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(ps_code),
                                         ID3D10Blob_GetBufferSize(ps_code), NULL, &ps));
    ID3D10Blob_Release(vs_code);
    ID3D10Blob_Release(ps_code);
    D3D11_RASTERIZER_DESC raster = {
        .FillMode = D3D11_FILL_SOLID, .CullMode = D3D11_CULL_NONE,
        .DepthClipEnable = TRUE, .MultisampleEnable = TRUE,
    };
    ID3D11RasterizerState *state = NULL;
    CHECK(ID3D11Device_CreateRasterizerState(device, &raster, &state));
    ID3D11DeviceContext_RSSetState(context, state);
    D3D11_VIEWPORT viewport = { .Width = 8, .Height = 8, .MaxDepth = 1 };
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);
    UINT support = 0;
    CHECK(ID3D11Device_CheckFormatSupport(device, DXGI_FORMAT_R8G8B8A8_UNORM, &support));
    D3D11_FEATURE_DATA_FORMAT_SUPPORT feature = { .InFormat = DXGI_FORMAT_R8G8B8A8_UNORM };
    CHECK(ID3D11Device_CheckFeatureSupport(device, D3D11_FEATURE_FORMAT_SUPPORT, &feature, sizeof(feature)));
    REQUIRE(feature.OutFormatSupport == support);
    REQUIRE(support & D3D11_FORMAT_SUPPORT_MULTISAMPLE_RENDERTARGET);
    REQUIRE(support & D3D11_FORMAT_SUPPORT_MULTISAMPLE_RESOLVE);

    const UINT counts[] = {0, 1, 2, 4, 8, 16, 32, 33};
    for (unsigned i = 0; i < sizeof(counts) / sizeof(counts[0]); ++i) {
        UINT samples = counts[i], quality = 99, quality2 = 99;
        int expected = samples == 1 || samples == 2 || samples == 4 ||
                       (clamped && samples >= 8 && samples <= 32);
        CHECK(ID3D11Device_CheckMultisampleQualityLevels(device, DXGI_FORMAT_R8G8B8A8_UNORM, samples, &quality));
        CHECK(ID3D11Device2_CheckMultisampleQualityLevels1(device2, DXGI_FORMAT_R8G8B8A8_UNORM, samples, 0, &quality2));
        REQUIRE(quality == (UINT)expected && quality2 == quality);
        D3D11_TEXTURE2D_DESC desc = {
            .Width = 8, .Height = 8, .MipLevels = 1, .ArraySize = 1,
            .Format = DXGI_FORMAT_R8G8B8A8_UNORM, .SampleDesc = {samples, 0},
            .Usage = D3D11_USAGE_DEFAULT, .BindFlags = D3D11_BIND_RENDER_TARGET,
        };
        ID3D11Texture2D *texture = NULL, *resolved = NULL, *staging = NULL;
        HRESULT hr = ID3D11Device_CreateTexture2D(device, &desc, NULL, &texture);
        printf("samples=%u quality=%u create=%08lx\n", samples, quality, (unsigned long)hr);
        /* Count 0 remains rejected by upstream's earlier dimension validation. */
        REQUIRE(SUCCEEDED(hr) == expected);
        if (!expected) { REQUIRE(!texture); continue; }
        ID3D11RenderTargetView *rtv = NULL;
        CHECK(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)texture, NULL, &rtv));
        const float color[] = {0, 0, 0, 0};
        ID3D11DeviceContext_ClearRenderTargetView(context, rtv, color);
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &rtv, NULL);
        ID3D11DeviceContext_Draw(context, 3, 0);
        ID3D11DeviceContext_OMSetRenderTargets(context, 0, NULL, NULL);
        desc.SampleDesc.Count = 1;
        CHECK(ID3D11Device_CreateTexture2D(device, &desc, NULL, &resolved));
        if (samples > 1)
            ID3D11DeviceContext_ResolveSubresource(context, (ID3D11Resource *)resolved, 0,
                                                  (ID3D11Resource *)texture, 0, desc.Format);
        else
            ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)resolved, (ID3D11Resource *)texture);
        desc.Usage = D3D11_USAGE_STAGING;
        desc.BindFlags = 0;
        desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        CHECK(ID3D11Device_CreateTexture2D(device, &desc, NULL, &staging));
        ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)staging, (ID3D11Resource *)resolved);
        D3D11_MAPPED_SUBRESOURCE mapped;
        CHECK(ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &mapped));
        for (UINT y = 0; y < 8; ++y) {
            const unsigned char *p = (unsigned char *)mapped.pData + y * mapped.RowPitch;
            for (UINT x = 0; x < 8; ++x, p += 4)
                REQUIRE(abs(p[0] - 64) <= 1 && abs(p[1] - 128) <= 1 && abs(p[2] - 191) <= 1 && p[3] == 255);
        }
        ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);
        ID3D11Texture2D_Release(staging);
        ID3D11Texture2D_Release(resolved);
        ID3D11RenderTargetView_Release(rtv);
        ID3D11Texture2D_Release(texture);
    }
    ID3D11RasterizerState_Release(state);
    ID3D11PixelShader_Release(ps);
    ID3D11VertexShader_Release(vs);
    ID3D11Device2_Release(device2);
    ID3D11DeviceContext_Release(context);
    ID3D11Device_Release(device);
    puts("MSAA queries, feature flags, shader draw, resolve and readback agree");
    return 0;
}
