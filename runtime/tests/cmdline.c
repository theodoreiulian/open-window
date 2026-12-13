#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

/* Prints the process command line and its arguments. With SMOKE_EXPECT_ARGV
   set to a '|'-separated list, exits non-zero unless argv[1..] equals it. */
int main(void)
{
    const WCHAR *line = GetCommandLineW();
    int argc = 0;
    WCHAR **argv = CommandLineToArgvW(line, &argc);
    if (!argv) return 1;
    printf("GetCommandLineW=%ls\n", line);
    for (int i = 1; i < argc; ++i) printf("argv[%d]=%ls\n", i, argv[i]);

    WCHAR expected[1024];
    DWORD length = GetEnvironmentVariableW(L"SMOKE_EXPECT_ARGV", expected, ARRAYSIZE(expected));
    if (!length) return 0;
    if (length >= ARRAYSIZE(expected)) return 1;
    int index = 1;
    WCHAR *context = NULL;
    for (WCHAR *token = wcstok(expected, L"|", &context); token; token = wcstok(NULL, L"|", &context), ++index)
    {
        if (index >= argc || wcscmp(argv[index], token))
        {
            fprintf(stderr, "argv[%d] should be %ls\n", index, token);
            return 1;
        }
    }
    if (index != argc)
    {
        fprintf(stderr, "Expected %d arguments, got %d\n", index - 1, argc - 1);
        return 1;
    }
    return 0;
}
