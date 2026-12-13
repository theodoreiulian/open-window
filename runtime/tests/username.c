#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shlobj.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

/* Checks the Windows user name and profile against SMOKE_EXPECT_USER. */
int main(void)
{
    WCHAR expected[64], name[64], profile[MAX_PATH], folder[MAX_PATH] = L"", want[MAX_PATH];
    char expected_ansi[64], name_ansi[64];
    DWORD size = ARRAYSIZE(name), size_ansi = sizeof(name_ansi);

    if (!GetEnvironmentVariableW(L"SMOKE_EXPECT_USER", expected, ARRAYSIZE(expected))) return 2;
    WideCharToMultiByte(CP_ACP, 0, expected, -1, expected_ansi, sizeof(expected_ansi), NULL, NULL);
    if (!GetUserNameW(name, &size) || !GetUserNameA(name_ansi, &size_ansi))
    {
        fprintf(stderr, "GetUserName failed: %lu\n", (unsigned long)GetLastError());
        return 1;
    }
    ExpandEnvironmentStringsW(L"%USERPROFILE%", profile, ARRAYSIZE(profile));
    SHGetFolderPathW(NULL, CSIDL_PROFILE, NULL, SHGFP_TYPE_CURRENT, folder);
    _snwprintf(want, ARRAYSIZE(want), L"C:\\users\\%ls", expected);
    want[ARRAYSIZE(want) - 1] = 0;

    printf("GetUserNameW=%ls GetUserNameA=%s\n", name, name_ansi);
    printf("%%USERPROFILE%%=%ls CSIDL_PROFILE=%ls\n", profile, folder);
    int failed = 0;
    if (wcscmp(name, expected) || strcmp(name_ansi, expected_ansi))
    {
        fprintf(stderr, "Expected user name %ls\n", expected);
        failed = 1;
    }
    if (_wcsicmp(profile, want) || _wcsicmp(folder, want))
    {
        fprintf(stderr, "Expected profile %ls\n", want);
        failed = 1;
    }
    DWORD attributes = GetFileAttributesW(want);
    if (attributes == INVALID_FILE_ATTRIBUTES || !(attributes & FILE_ATTRIBUTE_DIRECTORY))
    {
        fprintf(stderr, "Profile directory %ls is missing\n", want);
        failed = 1;
    }
    return failed;
}
