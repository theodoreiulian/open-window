#define WIN32_LEAN_AND_MEAN
#define VK_NO_PROTOTYPES
#include <windows.h>
#include <stdio.h>
#include <vulkan/vulkan.h>

int main(void)
{
    HMODULE loader = LoadLibraryA("vulkan-1.dll");
    if (!loader) return 1;
    PFN_vkGetInstanceProcAddr get_proc = (void *)GetProcAddress(loader, "vkGetInstanceProcAddr");
    if (!get_proc) return 2;

    PFN_vkCreateInstance create_instance = (void *)get_proc(NULL, "vkCreateInstance");
    if (!create_instance) return 3;
    const VkApplicationInfo app = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "Open Window Vulkan smoke test",
        .apiVersion = VK_API_VERSION_1_1,
    };
    const VkInstanceCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app,
    };
    VkInstance instance;
    VkResult result = create_instance(&info, NULL, &instance);
    if (result != VK_SUCCESS)
    {
        fprintf(stderr, "vkCreateInstance failed: %d\n", result);
        return 4;
    }

    PFN_vkEnumeratePhysicalDevices enumerate = (void *)get_proc(instance, "vkEnumeratePhysicalDevices");
    PFN_vkGetPhysicalDeviceProperties properties = (void *)get_proc(instance, "vkGetPhysicalDeviceProperties");
    PFN_vkDestroyInstance destroy_instance = (void *)get_proc(instance, "vkDestroyInstance");
    if (!enumerate || !properties || !destroy_instance) return 5;

    VkPhysicalDevice device;
    uint32_t count = 1;
    result = enumerate(instance, &count, &device);
    if (result < 0 || !count)
    {
        fprintf(stderr, "vkEnumeratePhysicalDevices returned %d and %u devices\n", result, count);
        destroy_instance(instance, NULL);
        return 6;
    }
    VkPhysicalDeviceProperties adapter;
    properties(device, &adapter);
    printf("Vulkan %u.%u.%u on %s\n", VK_API_VERSION_MAJOR(adapter.apiVersion),
           VK_API_VERSION_MINOR(adapter.apiVersion), VK_API_VERSION_PATCH(adapter.apiVersion),
           adapter.deviceName);
    destroy_instance(instance, NULL);
    return 0;
}
