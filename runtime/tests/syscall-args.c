#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winternl.h>
#include <stdio.h>

/* Checks that BOOLEAN syscall arguments with stale upper bits are read as
   their low byte. The Unix side receives NtQueryDirectoryObject's restart
   argument in r8 (SysV), copied from the caller's full stack slot, so this
   probe passes restart=FALSE and single_entry=TRUE with dirty upper bytes
   through a full-width prototype. Without the fix the query restarts on
   every call, and GetLogicalDrives, which enumerates \?? the same way,
   never returns. */

typedef struct
{
    UNICODE_STRING ObjectName;
    UNICODE_STRING ObjectTypeName;
} DIRECTORY_INFORMATION;

typedef NTSTATUS (WINAPI *open_directory)(HANDLE *, ACCESS_MASK, OBJECT_ATTRIBUTES *);
typedef NTSTATUS (WINAPI *query_directory)(HANDLE, void *, ULONG, ULONG_PTR, ULONG_PTR, ULONG *, ULONG *);

#define DIRTY_FALSE ((ULONG_PTR)0xffffff00u)
#define DIRTY_TRUE ((ULONG_PTR)0xffffff01u)
#define NO_MORE_ENTRIES ((NTSTATUS)0x8000001a)

static int enumerate(void)
{
    HMODULE ntdll = GetModuleHandleA("ntdll.dll");
    open_directory open = (open_directory)(void *)GetProcAddress(ntdll, "NtOpenDirectoryObject");
    query_directory query = (query_directory)(void *)GetProcAddress(ntdll, "NtQueryDirectoryObject");
    if (!open || !query) return 1;

    WCHAR name_buffer[] = L"\\??";
    UNICODE_STRING name = { sizeof(name_buffer) - sizeof(WCHAR), sizeof(name_buffer), name_buffer };
    OBJECT_ATTRIBUTES attributes = { .Length = sizeof(attributes), .ObjectName = &name,
                                     .Attributes = OBJ_CASE_INSENSITIVE };
    HANDLE directory;
    NTSTATUS status = open(&directory, 0x0001 /* DIRECTORY_QUERY */, &attributes);
    if (status)
    {
        fprintf(stderr, "NtOpenDirectoryObject(\\?" "?) failed: 0x%08lx\n", (unsigned long)status);
        return 1;
    }

    union { DIRECTORY_INFORMATION info; BYTE bytes[4096]; } buffer;
    ULONG context = 0, size, entries = 0, previous = 0;
    for (;;)
    {
        status = query(directory, &buffer, sizeof(buffer), DIRTY_TRUE, DIRTY_FALSE, &context, &size);
        if (status == NO_MORE_ENTRIES) break;
        if (status)
        {
            fprintf(stderr, "NtQueryDirectoryObject failed: 0x%08lx\n", (unsigned long)status);
            return 1;
        }
        if (++entries > 4096 || (entries > 1 && context <= previous))
        {
            fprintf(stderr, "NtQueryDirectoryObject restarted: entry %lu, context %lu after %lu\n",
                    (unsigned long)entries, (unsigned long)context, (unsigned long)previous);
            return 1;
        }
        previous = context;
    }
    CloseHandle(directory);
    printf("NtQueryDirectoryObject(\\?" "?) ended after %lu entries\n", (unsigned long)entries);
    return entries == 0;
}

static DWORD WINAPI logical_drives(void *result)
{
    *(DWORD *)result = GetLogicalDrives();
    return 0;
}

int main(void)
{
    int failed = 0;
    failed |= enumerate();
    DWORD drives = 0;
    HANDLE thread = CreateThread(NULL, 0, logical_drives, &drives, 0, NULL);
    if (!thread || WaitForSingleObject(thread, 15000) != WAIT_OBJECT_0)
    {
        fprintf(stderr, "GetLogicalDrives did not return within 15 s\n");
        ExitProcess(1);
    }
    printf("GetLogicalDrives=0x%08lx\n", (unsigned long)drives);
    if (!(drives & (1u << 2)))
    {
        fprintf(stderr, "GetLogicalDrives is missing C:\n");
        failed = 1;
    }
    return failed;
}
