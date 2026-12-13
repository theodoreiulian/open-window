#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <string.h>

/* Starts argv[1] as a child process and returns its exit code. An optional
   argv[2] of the form NAME=VALUE is set in this process's Windows environment
   first, so the child inherits it the way a game inherits SteamAppId from
   Steam: in its Windows environment only, not in the Unix one. */
int main(int argc, char **argv)
{
    if (argc != 2 && argc != 3) return 2;
    if (argc == 3)
    {
        char name[256];
        const char *equals = strchr(argv[2], '=');
        if (!equals || equals == argv[2] || (size_t)(equals - argv[2]) >= sizeof(name)) return 2;
        memcpy(name, argv[2], equals - argv[2]);
        name[equals - argv[2]] = 0;
        if (!SetEnvironmentVariableA(name, equals + 1)) return 2;
    }
    STARTUPINFOA startup = {.cb = sizeof(startup)};
    PROCESS_INFORMATION process;
    if (!CreateProcessA(NULL, argv[1], NULL, NULL, FALSE, 0, NULL, NULL, &startup, &process))
    {
        fprintf(stderr, "CreateProcessA failed: %lu\n", (unsigned long)GetLastError());
        return 3;
    }
    DWORD code = 4;
    if (WaitForSingleObject(process.hProcess, INFINITE) == WAIT_OBJECT_0)
        GetExitCodeProcess(process.hProcess, &code);
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    return code;
}
