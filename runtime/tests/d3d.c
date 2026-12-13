#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <d3d9.h>
#include <d3d11.h>
#include <dxgi.h>

static int identify_module(const char *dll, char *const *expected)
{
    const unsigned char *base = (void *)GetModuleHandleA(dll);
    if (!base)
        return 1;
    const IMAGE_DOS_HEADER *dos = (const void *)base;
    const IMAGE_NT_HEADERS *pe = (const void *)(base + dos->e_lfanew);
    DWORD size = pe->OptionalHeader.SizeOfImage, stamp = pe->FileHeader.TimeDateStamp;
    printf("%s SizeOfImage=0x%lx TimeDateStamp=0x%lx\n", dll,
           (unsigned long)size, (unsigned long)stamp);
    if (size != strtoul(expected[0], NULL, 0) || stamp != strtoul(expected[1], NULL, 0))
    {
        fprintf(stderr, "Loaded a different %s than the selected backend\n", dll);
        return 1;
    }
    return 0;
}

static int probe_d3d11(void)
{
    PFN_D3D11_CREATE_DEVICE create_device = (void *)GetProcAddress(GetModuleHandleA("d3d11.dll"),
                                                                 "D3D11CreateDevice");
    if (!create_device) return 1;
    ID3D11Device *device = NULL;
    IDXGIDevice *dxgi = NULL;
    IDXGIAdapter *adapter = NULL;
    DXGI_ADAPTER_DESC desc;
    D3D_FEATURE_LEVEL level;
    HRESULT hr = create_device(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0,
                                  NULL, 0, D3D11_SDK_VERSION, &device, &level, NULL);
    if (SUCCEEDED(hr))
        hr = ID3D11Device_QueryInterface(device, &IID_IDXGIDevice, (void **)&dxgi);
    if (SUCCEEDED(hr))
        hr = IDXGIDevice_GetAdapter(dxgi, &adapter);
    if (SUCCEEDED(hr))
        hr = IDXGIAdapter_GetDesc(adapter, &desc);
    if (SUCCEEDED(hr))
        printf("D3D11 hardware device on %ls, feature level 0x%x\n", desc.Description, level);
    else
        fprintf(stderr, "D3D11 hardware device probe failed: HRESULT 0x%08lx\n", (unsigned long)hr);
    if (adapter) IDXGIAdapter_Release(adapter);
    if (dxgi) IDXGIDevice_Release(dxgi);
    if (device) ID3D11Device_Release(device);
    return FAILED(hr);
}

static int probe_d3d9(void)
{
    IDirect3D9 *(WINAPI *create_d3d9)(UINT) = (void *)GetProcAddress(GetModuleHandleA("d3d9.dll"),
                                                                   "Direct3DCreate9");
    if (!create_d3d9) return 1;
    IDirect3D9 *d3d = create_d3d9(D3D_SDK_VERSION);
    if (!d3d)
    {
        fprintf(stderr, "Direct3DCreate9 failed\n");
        return 1;
    }
    HWND window = CreateWindowExA(0, "STATIC", "Open Window D3D9 smoke test",
                                  WS_OVERLAPPEDWINDOW, 0, 0, 128, 128, NULL, NULL,
                                  GetModuleHandleA(NULL), NULL);
    D3DPRESENT_PARAMETERS params = {
        .Windowed = TRUE, .SwapEffect = D3DSWAPEFFECT_DISCARD, .hDeviceWindow = window,
        .BackBufferWidth = 128, .BackBufferHeight = 128,
    };
    D3DADAPTER_IDENTIFIER9 desc;
    IDirect3DDevice9 *device = NULL;
    HRESULT hr = IDirect3D9_GetAdapterIdentifier(d3d, D3DADAPTER_DEFAULT, 0, &desc);
    if (SUCCEEDED(hr))
        hr = IDirect3D9_CreateDevice(d3d, D3DADAPTER_DEFAULT, D3DDEVTYPE_HAL, window,
                                    D3DCREATE_SOFTWARE_VERTEXPROCESSING, &params, &device);
    if (SUCCEEDED(hr))
        printf("D3D9 hardware device on %s\n", desc.Description);
    else
        fprintf(stderr, "D3D9 hardware device probe failed: HRESULT 0x%08lx\n", (unsigned long)hr);
    if (device) IDirect3DDevice9_Release(device);
    if (window) DestroyWindow(window);
    IDirect3D9_Release(d3d);
    return FAILED(hr);
}

int main(int argc, char **argv)
{
    if (argc != 4) return 2;
    char dll[16];
    snprintf(dll, sizeof(dll), "%s.dll", argv[1]);
    if (!LoadLibraryA(dll))
    {
        fprintf(stderr, "Cannot load %s: Win32 error %lu\n", dll, (unsigned long)GetLastError());
        return 1;
    }
    if (!strcmp(argv[1], "d3d9"))
        return identify_module("d3d9.dll", argv + 2) || probe_d3d9();
    if (!strcmp(argv[1], "d3d11"))
        return identify_module("d3d11.dll", argv + 2) || probe_d3d11();
    return 2;
}
