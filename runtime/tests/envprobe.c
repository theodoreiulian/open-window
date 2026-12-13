#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include <windows.h>

/* Checks this process's Windows environment, as PE modules such as DXMT's
   d3d11.dll read it (GetEnvironmentVariableW), against SMOKE_EXPECT_ENV: a
   list of NAME=VALUE items separated by ';', where !NAME means NAME must be
   absent. Each expected name must appear once in the block. Exits 0 when
   everything matches. */
static int occurrences(const WCHAR *block, const WCHAR *name)
{
    int count = 0;
    const size_t length = wcslen(name);
    for (const WCHAR *entry = block; *entry; entry += wcslen(entry) + 1)
        if (!_wcsnicmp(entry, name, length) && entry[length] == '=') ++count;
    return count;
}

int main(void)
{
    WCHAR expect[4096], value[4096];
    if (!GetEnvironmentVariableW(L"SMOKE_EXPECT_ENV", expect, ARRAYSIZE(expect)))
    {
        fprintf(stderr, "SMOKE_EXPECT_ENV is not set\n");
        return 2;
    }
    WCHAR *block = GetEnvironmentStringsW();
    int failures = 0;
    WCHAR *context = NULL;
    for (WCHAR *item = wcstok(expect, L";", &context); item; item = wcstok(NULL, L";", &context))
    {
        if (item[0] == '!')
        {
            if (GetEnvironmentVariableW(item + 1, value, ARRAYSIZE(value)) ||
                GetLastError() != ERROR_ENVVAR_NOT_FOUND)
            {
                fprintf(stderr, "%ls is set to '%ls', expected absent\n", item + 1, value);
                ++failures;
            }
            continue;
        }
        WCHAR *equals = wcschr(item, '=');
        if (!equals) return 2;
        *equals = 0;
        const DWORD length = GetEnvironmentVariableW(item, value, ARRAYSIZE(value));
        if (!length || wcscmp(value, equals + 1))
        {
            fprintf(stderr, "%ls is '%ls', expected '%ls'\n", item, length ? value : L"<unset>", equals + 1);
            ++failures;
        }
        else if (occurrences(block, item) != 1)
        {
            fprintf(stderr, "%ls appears %d times in the environment block\n", item, occurrences(block, item));
            ++failures;
        }
        else
            printf("%ls=%ls\n", item, value);
    }
    FreeEnvironmentStringsW(block);
    return failures ? 1 : 0;
}
