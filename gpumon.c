// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * GPU Usage Monitor plugin for LXPanel.
 * Copyright (C) 2026 The lxpanel-gpumon authors
 *
 * Draws a scrolling bar graph of NVIDIA GPU utilization, in the same style as
 * the built-in "CPU Usage Monitor". The numbers come from NVML (libnvidia-ml,
 * the library behind nvidia-smi). It is loaded at run time, so the panel still
 * starts normally if the NVIDIA driver is missing.
 */

#include <dlfcn.h>
#include <string.h>
#include <gtk/gtk.h>
#include <lxpanel/plugin.h>

#define BORDER_SIZE          2
#define PANEL_HEIGHT_DEFAULT 26
#define UPDATE_INTERVAL_MS   1500       /* same as the CPU monitor */
#define GRAPH_COLOR          "#ffa500"  /* bar colour; the CPU monitor uses "green" */
#define GPU_INDEX            0          /* first NVIDIA GPU, as numbered by nvidia-smi */

/* The few NVML declarations needed here (from nvml.h in the CUDA toolkit). */
typedef int nvmlReturn_t;
typedef struct nvmlDevice_st *nvmlDevice_t;
typedef struct { unsigned int gpu, memory; } nvmlUtilization_t;
typedef struct { unsigned long long total, free, used; } nvmlMemory_t;
/* v2 leaves out memory the driver reserves for itself, matching nvidia-smi. */
typedef struct { unsigned int version; unsigned long long total, reserved, free, used; } nvmlMemory_v2_t;
#define NVML_MEMORY_V2       ((unsigned int) (sizeof(nvmlMemory_v2_t) | (2U << 24)))
#define NVML_SUCCESS         0
#define NVML_TEMPERATURE_GPU 0

typedef struct {
    GtkWidget *da;
    cairo_surface_t *pixmap;
    GdkRGBA color;
    guint timer;
    float *samples;             /* ring buffer, one 0..1 sample per pixel column */
    unsigned int ring_cursor;   /* oldest sample, drawn at the left edge */
    unsigned int width, height;

    void *lib;
    gboolean nvml_ready;
    nvmlDevice_t device;
    char name[96];
    nvmlReturn_t (*Init)(void);
    nvmlReturn_t (*Shutdown)(void);
    nvmlReturn_t (*GetHandleByIndex)(unsigned int, nvmlDevice_t *);
    nvmlReturn_t (*GetName)(nvmlDevice_t, char *, unsigned int);
    nvmlReturn_t (*GetUtilizationRates)(nvmlDevice_t, nvmlUtilization_t *);
    nvmlReturn_t (*GetMemoryInfo)(nvmlDevice_t, nvmlMemory_t *);
    nvmlReturn_t (*GetMemoryInfo_v2)(nvmlDevice_t, nvmlMemory_v2_t *); /* may be missing on old drivers */
    nvmlReturn_t (*GetTemperature)(nvmlDevice_t, int, unsigned int *);
} GPUPlugin;

static gboolean nvml_open(GPUPlugin *g)
{
    if (g->nvml_ready)
        return TRUE;

    if (g->lib == NULL) {
        g->lib = dlopen("libnvidia-ml.so.1", RTLD_LAZY | RTLD_LOCAL);
        if (g->lib == NULL)
            return FALSE;
#define LOAD(field, symbol) *(void **)(&g->field) = dlsym(g->lib, symbol)
        LOAD(Init, "nvmlInit_v2");
        LOAD(Shutdown, "nvmlShutdown");
        LOAD(GetHandleByIndex, "nvmlDeviceGetHandleByIndex_v2");
        LOAD(GetName, "nvmlDeviceGetName");
        LOAD(GetUtilizationRates, "nvmlDeviceGetUtilizationRates");
        LOAD(GetMemoryInfo, "nvmlDeviceGetMemoryInfo");
        LOAD(GetMemoryInfo_v2, "nvmlDeviceGetMemoryInfo_v2");
        LOAD(GetTemperature, "nvmlDeviceGetTemperature");
#undef LOAD
        if (!g->Init || !g->Shutdown || !g->GetHandleByIndex || !g->GetName ||
            !g->GetUtilizationRates || !g->GetMemoryInfo || !g->GetTemperature) {
            dlclose(g->lib);
            g->lib = NULL;
            return FALSE;
        }
    }

    if (g->Init() != NVML_SUCCESS)
        return FALSE;
    if (g->GetHandleByIndex(GPU_INDEX, &g->device) != NVML_SUCCESS) {
        g->Shutdown();
        return FALSE;
    }
    if (g->GetName(g->device, g->name, sizeof g->name) != NVML_SUCCESS)
        g_strlcpy(g->name, "NVIDIA GPU", sizeof g->name);
    g->nvml_ready = TRUE;
    return TRUE;
}

static void nvml_close(GPUPlugin *g)
{
    if (g->nvml_ready) {
        g->Shutdown();
        g->nvml_ready = FALSE;
    }
}

static void redraw_pixmap(GPUPlugin *g)
{
    cairo_t *cr;
    unsigned int i, cur = g->ring_cursor;

    if (g->pixmap == NULL || g->samples == NULL)
        return;

    cr = cairo_create(g->pixmap);
    cairo_set_source_rgb(cr, 0, 0, 0);
    cairo_paint(cr);

    gdk_cairo_set_source_rgba(cr, &g->color);
    cairo_set_line_width(cr, 1.0);
    for (i = 0; i < g->width; i++) {
        float v = g->samples[cur];
        if (v > 0) {
            cairo_move_to(cr, i + 0.5, g->height);
            cairo_line_to(cr, i + 0.5, g->height - v * g->height);
        }
        if (++cur >= g->width)
            cur = 0;
    }
    cairo_stroke(cr);
    cairo_destroy(cr);
    gtk_widget_queue_draw(g->da);
}

static gboolean gpu_update(GPUPlugin *g)
{
    GSource *src = g_main_current_source();
    nvmlUtilization_t util;
    float sample = 0;
    char *tip;

    if (src != NULL && g_source_is_destroyed(src))
        return FALSE;

    if (nvml_open(g) && g->GetUtilizationRates(g->device, &util) == NVML_SUCCESS) {
        nvmlMemory_t mem;
        nvmlMemory_v2_t mem2 = { .version = NVML_MEMORY_V2 };
        unsigned int temp;
        GString *s = g_string_new(NULL);

        sample = util.gpu / 100.0f;
        g_string_append_printf(s, "%s\nGPU usage: %u%%", g->name, util.gpu);
        if (g->GetMemoryInfo_v2 && g->GetMemoryInfo_v2(g->device, &mem2) == NVML_SUCCESS)
            g_string_append_printf(s, "\nMemory: %llu / %llu MiB", mem2.used >> 20, mem2.total >> 20);
        else if (g->GetMemoryInfo(g->device, &mem) == NVML_SUCCESS)
            g_string_append_printf(s, "\nMemory: %llu / %llu MiB", mem.used >> 20, mem.total >> 20);
        if (g->GetTemperature(g->device, NVML_TEMPERATURE_GPU, &temp) == NVML_SUCCESS)
            g_string_append_printf(s, "\nTemperature: %u °C", temp);
        tip = g_string_free(s, FALSE);
    } else {
        nvml_close(g); /* start over on the next tick, e.g. after a driver reload */
        tip = g_strdup("GPU usage: unavailable (is the NVIDIA driver loaded?)");
    }

    if (g->samples != NULL) {
        g->samples[g->ring_cursor] = sample;
        if (++g->ring_cursor >= g->width)
            g->ring_cursor = 0;
        redraw_pixmap(g);
    }
    gtk_widget_set_tooltip_text(g->da, tip);
    g_free(tip);
    return TRUE;
}

static gboolean configure_event(GtkWidget *widget, GdkEventConfigure *event, GPUPlugin *g)
{
    GtkAllocation a;
    int w, h;

    gtk_widget_get_allocation(widget, &a);
    w = a.width - BORDER_SIZE * 2;
    h = a.height - BORDER_SIZE * 2;
    if (w <= 0 || h <= 0)
        return TRUE;

    if ((unsigned int) w != g->width) {
        /* Keep the newest samples, right-aligned, when the width changes. */
        float *ns = g_new0(float, w);
        if (g->samples != NULL) {
            unsigned int keep = MIN((unsigned int) w, g->width), i;
            for (i = 0; i < keep; i++)
                ns[w - keep + i] = g->samples[(g->ring_cursor + g->width - keep + i) % g->width];
            g_free(g->samples);
        }
        g->samples = ns;
        g->ring_cursor = 0;
        g->width = w;
    }
    g->height = h;

    if (g->pixmap != NULL)
        cairo_surface_destroy(g->pixmap);
    g->pixmap = cairo_image_surface_create(CAIRO_FORMAT_RGB24, w, h);
    redraw_pixmap(g);
    return TRUE;
}

static gboolean draw(GtkWidget *widget, cairo_t *cr, GPUPlugin *g)
{
    if (g->pixmap != NULL) {
        cairo_set_source_surface(cr, g->pixmap, BORDER_SIZE, BORDER_SIZE);
        cairo_paint(cr);
    }
    return FALSE;
}

static void gpu_destructor(gpointer user_data)
{
    GPUPlugin *g = user_data;

    g_source_remove(g->timer);
    nvml_close(g);
    if (g->pixmap != NULL)
        cairo_surface_destroy(g->pixmap);
    g_free(g->samples);
    g_free(g);
}

static GtkWidget *gpu_constructor(LXPanel *panel, config_setting_t *settings)
{
    GPUPlugin *g = g_new0(GPUPlugin, 1);
    GtkWidget *p = gtk_event_box_new();

    gtk_container_set_border_width(GTK_CONTAINER(p), 1);
    lxpanel_plugin_set_data(p, g, gpu_destructor);

    g->da = gtk_drawing_area_new();
    gtk_widget_set_size_request(g->da, 40, PANEL_HEIGHT_DEFAULT);
    gtk_widget_add_events(g->da, GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK);
    gtk_container_add(GTK_CONTAINER(p), g->da);
    gdk_rgba_parse(&g->color, GRAPH_COLOR);

    g_signal_connect(g->da, "configure-event", G_CALLBACK(configure_event), g);
    g_signal_connect(g->da, "draw", G_CALLBACK(draw), g);

    g->timer = g_timeout_add(UPDATE_INTERVAL_MS, (GSourceFunc) gpu_update, g);
    gtk_widget_show(g->da);
    return p;
}

FM_DEFINE_MODULE(lxpanel_gtk, gpumon)

LXPanelPluginInit fm_module_init_lxpanel_gtk = {
    .name = "GPU Usage Monitor",
    .description = "Display NVIDIA GPU usage",
    .new_instance = gpu_constructor,
};
