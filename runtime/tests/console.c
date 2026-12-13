#include <stdio.h>
#include <windows.h>

int main(void)
{
    BOOL wow64 = FALSE;
    if (!IsWow64Process(GetCurrentProcess(), &wow64))
        return 1;
    printf("console %zu-bit, WoW64=%d\n", sizeof(void *) * 8, wow64);
    return wow64 != (sizeof(void *) == 4);
}
