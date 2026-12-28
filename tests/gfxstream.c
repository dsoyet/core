#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <gfxstream/virtio-gpu-gfxstream-renderer.h>
#include <rutabaga_gfx_ffi.h>

static volatile LONG completed, callbacks;

static void on_stream_fence(void *cookie, struct stream_renderer_fence *fence)
{
    (void)cookie;
    InterlockedExchange(&completed, (LONG)fence->fence_id);
    InterlockedIncrement(&callbacks);
}

static void on_rutabaga_fence(uint64_t cookie, const struct rutabaga_fence *fence)
{
    (void)cookie;
    InterlockedExchange(&completed, (LONG)fence->fence_id);
    InterlockedIncrement(&callbacks);
}

static int test_stream(uint32_t id)
{
    struct stream_renderer_param params[] = {
        {STREAM_RENDERER_PARAM_USER_DATA, 0},
        {STREAM_RENDERER_PARAM_RENDERER_FLAGS, STREAM_RENDERER_FLAGS_USE_SURFACELESS_BIT |
            STREAM_RENDERER_FLAGS_USE_VK_BIT | STREAM_RENDERER_FLAGS_USE_EXTERNAL_BLOB},
        {STREAM_RENDERER_PARAM_FENCE_CALLBACK, (uintptr_t)on_stream_fence},
        {STREAM_RENDERER_PARAM_WIN0_WIDTH, 320},
        {STREAM_RENDERER_PARAM_WIN0_HEIGHT, 240},
    };
    int result = stream_renderer_init(params, ARRAYSIZE(params));
    if (result) {
        fprintf(stderr, "gfxstream init failed %d\n", result);
        return 1;
    }
    uint32_t version = 0, size = 0;
    stream_renderer_get_cap_set(RUTABAGA_CAPSET_GFXSTREAM_VULKAN, &version, &size);
    // PIPE_TEXTURE_2D, VIRGL_FORMAT_B8G8R8A8_UNORM, VIRGL_BIND_RENDER_TARGET.
    struct stream_renderer_resource_create_args image = {
        .handle = 5, .target = 2, .format = 1, .bind = 2,
        .width = 320, .height = 240, .depth = 1, .array_size = 1,
    };
    struct stream_renderer_handle handle = {0};
    result = stream_renderer_resource_create(&image, NULL, 0);
    if (!result) {
        result = stream_renderer_export_blob(image.handle, &handle);
        if (!result && (handle.handle_type != STREAM_HANDLE_TYPE_MEM_OPAQUE_WIN32 ||
                        !CloseHandle((HANDLE)(intptr_t)handle.os_handle))) {
            result = -1;
        }
        stream_renderer_resource_unref(image.handle);
    }
    struct stream_renderer_fence fence = {.flags = STREAM_RENDERER_FLAG_FENCE, .fence_id = id};
    int signal = stream_renderer_create_fence(&fence);
    stream_renderer_teardown();
    printf("gfxstream bytes=%u image=%d type=%u signal=%d completed=%ld\n",
           size, result, handle.handle_type, signal, completed);
    return !size || result || signal || completed != (LONG)id || callbacks != (LONG)id;
}

static int test_rutabaga(void)
{
    struct rutabaga *rt = NULL;
    const struct rutabaga_builder builder = {
        .capset_mask = 1ull << RUTABAGA_CAPSET_GFXSTREAM_VULKAN,
        .wsi = RUTABAGA_WSI_SURFACELESS,
        .fence_cb = on_rutabaga_fence,
    };
    int result = rutabaga_init(&builder, &rt);
    if (result || !rt) {
        fprintf(stderr, "Rutabaga init failed %d\n", result);
        return 1;
    }
    uint32_t cap = 0, version = 0, size = 0;
    result = rutabaga_get_capset_info(rt, 0, &cap, &version, &size);
    if (!result && cap == RUTABAGA_CAPSET_GFXSTREAM_VULKAN && size) {
        uint8_t *data = malloc(size);
        result = data ? rutabaga_get_capset(rt, cap, version, data, size) : -1;
        free(data);
    } else {
        result = -1;
    }
    const struct rutabaga_fence fence = {.flags = RUTABAGA_FLAG_FENCE, .fence_id = 7};
    int signal = rutabaga_create_fence(rt, &fence);
    int finish = rutabaga_finish(&rt);
    printf("Rutabaga cap=%u bytes=%u result=%d signal=%d completed=%ld finish=%d\n",
           cap, size, result, signal, completed, finish);
    return result || signal || completed != 7 || callbacks != 3 || finish;
}

int main(void)
{
    return test_stream(1) || test_stream(2) || test_rutabaga();
}
