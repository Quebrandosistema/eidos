/* Experimental SDL3 GPU host adapter for Nintendo Switch.
 * Generic platform code; the normal SDL2/OpenGL build is unchanged.
 * Enable only with EIDOS_SWITCH_NATIVE_GPU and a generated DKSH table.
 */
#ifndef EIDOS_SWITCH_NATIVE_GPU_H
#define EIDOS_SWITCH_NATIVE_GPU_H
#include <SDL3/SDL.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    const unsigned char *spirv;
    size_t spirv_size;
    SDL_GPUShaderStage stage;
    const unsigned char *dksh;
    size_t dksh_size;
} SwitchShaderVariant;
#include "native_dksh_table.h"

/* This is the default only when the existing Native renderer is selected.
 * A host-specific override remains useful until the settings UI exposes names. */
static inline const char *switch_native_driver(const char *requested)
{
    static char value[32];
    if (requested && *requested) return requested;
    FILE *f = fopen("sdmc:/switch/eidos/native_driver.txt", "r");
    if (f) {
        if (!fgets(value, sizeof value, f)) value[0] = 0;
        fclose(f);
        value[strcspn(value, "\r\n")] = 0;
        if (!strcmp(value, "vulkan") || !strcmp(value, "deko3d")) return value;
    }
    return "vulkan";
}

static inline SDL_GPUDevice *switch_native_create_device(SDL_GPUShaderFormat formats, bool debug, const char *requested)
{
    const char *driver = switch_native_driver(requested);
    if (!strcmp(driver, "deko3d")) formats = SDL_GPU_SHADERFORMAT_PRIVATE;
    else if (!strcmp(driver, "vulkan")) formats = SDL_GPU_SHADERFORMAT_SPIRV;
    return SDL_CreateGPUDevice(formats, debug, driver);
}

static inline bool switch_native_is_deko(SDL_GPUDevice *dev)
{
    const char *driver = dev ? SDL_GetGPUDeviceDriver(dev) : NULL;
    return driver && !strcmp(driver, "deko3d");
}

/* The module selects its existing SPIR-V shaders; the host selects exact
 * offline-converted DKSH variants before forwarding the call to SDL. */
static inline SDL_GPUShaderFormat switch_native_shader_formats(SDL_GPUDevice *dev)
{
    return switch_native_is_deko(dev) ? SDL_GPU_SHADERFORMAT_SPIRV : SDL_GetGPUShaderFormats(dev);
}

static inline SDL_GPUShader *switch_native_create_shader(SDL_GPUDevice *dev, const SDL_GPUShaderCreateInfo *ci)
{
    if (!switch_native_is_deko(dev)) return SDL_CreateGPUShader(dev, ci);
    if (ci->format == SDL_GPU_SHADERFORMAT_PRIVATE) return SDL_CreateGPUShader(dev, ci);
    if (ci->format == SDL_GPU_SHADERFORMAT_SPIRV && ci->code) {
        for (size_t i = 0; i < sizeof switch_shader_variants / sizeof switch_shader_variants[0]; ++i) {
            const SwitchShaderVariant *v = &switch_shader_variants[i];
            if (v->stage == ci->stage && v->spirv_size == ci->code_size &&
                v->dksh_size && !memcmp(v->spirv, ci->code, ci->code_size)) {
                SDL_GPUShaderCreateInfo native = *ci;
                native.code = v->dksh;
                native.code_size = v->dksh_size;
                native.format = SDL_GPU_SHADERFORMAT_PRIVATE;
                native.entrypoint = "main";
                return SDL_CreateGPUShader(dev, &native);
            }
        }
    }
    SDL_SetError("Deko3D: no matching offline DKSH shader variant");
    return NULL;
}

/* Prevent implicit EGL ownership of the buffer queue for GPU windows.
 * Explicit OpenGL windows still use their normal SDL creation path. */
static inline SDL_Window *switch_native_create_window(const char *title, int w, int h, SDL_WindowFlags flags)
{
    if (w > 1280) w = 1280;
    if (h > 720) h = 720;
    flags &= ~SDL_WINDOW_RESIZABLE;
    if (flags & (SDL_WINDOW_OPENGL | SDL_WINDOW_VULKAN | SDL_WINDOW_METAL))
        return SDL_CreateWindow(title, w, h, flags);
    SDL_PropertiesID p = SDL_CreateProperties();
    if (!p) return NULL;
    SDL_Window *window = NULL;
    if (SDL_SetStringProperty(p, SDL_PROP_WINDOW_CREATE_TITLE_STRING, title ? title : "eidos") &&
        SDL_SetNumberProperty(p, SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER, w) &&
        SDL_SetNumberProperty(p, SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER, h) &&
        SDL_SetNumberProperty(p, SDL_PROP_WINDOW_CREATE_FLAGS_NUMBER, flags) &&
        SDL_SetBooleanProperty(p, SDL_PROP_WINDOW_CREATE_EXTERNAL_GRAPHICS_CONTEXT_BOOLEAN, true))
        window = SDL_CreateWindowWithProperties(p);
    SDL_DestroyProperties(p);
    return window;
}
#endif
