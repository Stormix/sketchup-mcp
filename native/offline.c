#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// The standalone SDK has a process-global lifetime. Only --offline-worker
// calls these entry points, once per request. No SDK code runs in the server.
typedef struct { void *p; } Ref;
typedef struct { double xyz[3]; } Point;
typedef struct { Point low, high; } Bounds;
typedef struct { double values[16]; } Matrix;
typedef int Result;

#define SYMBOLS(X) \
    X(void, SUInitialize, (void)) \
    X(void, SUTerminate, (void)) \
    X(void, SUGetAPIVersion, (size_t *, size_t *)) \
    X(Result, SUModelCreate, (Ref *)) \
    X(Result, SUModelCreateFromFileWithStatus, (Ref *, const char *, int *)) \
    X(Result, SUModelSaveToFile, (Ref, const char *)) \
    X(Result, SUModelRelease, (Ref *)) \
    X(Result, SUModelGetVersion, (Ref, int *, int *, int *)) \
    X(Result, SUModelGetEntities, (Ref, Ref *)) \
    X(Result, SUModelGetNumMaterials, (Ref, size_t *)) \
    X(Result, SUModelGetNumLayers, (Ref, size_t *)) \
    X(Result, SUModelGetNumScenes, (Ref, size_t *)) \
    X(Result, SUModelGetNumComponentDefinitions, (Ref, size_t *)) \
    X(Result, SUModelGetNumGroupDefinitions, (Ref, size_t *)) \
    X(Result, SUModelGetComponentDefinitions, (Ref, size_t, Ref *, size_t *)) \
    X(Result, SUModelGetGroupDefinitions, (Ref, size_t, Ref *, size_t *)) \
    X(Result, SUComponentDefinitionGetEntities, (Ref, Ref *)) \
    X(Result, SUEntitiesGetNumFaces, (Ref, size_t *)) \
    X(Result, SUEntitiesGetFaces, (Ref, size_t, Ref *, size_t *)) \
    X(Ref, SUFaceToEntity, (Ref)) \
    X(Result, SUEntitiesErase, (Ref, size_t, Ref *)) \
    X(Result, SUEntitiesGetNumEdges, (Ref, bool, size_t *)) \
    X(Result, SUEntitiesGetNumInstances, (Ref, size_t *)) \
    X(Result, SUEntitiesGetNumGroups, (Ref, size_t *)) \
    X(Result, SUEntitiesGetBoundingBox, (Ref, Bounds *)) \
    X(Result, SUGroupCreate, (Ref *)) \
    X(Result, SUGroupSetName, (Ref, const char *)) \
    X(Result, SUGroupSetTransform, (Ref, const Matrix *)) \
    X(Result, SUGroupGetEntities, (Ref, Ref *)) \
    X(Ref, SUGroupToDrawingElement, (Ref)) \
    X(Ref, SUGroupToEntity, (Ref)) \
    X(Result, SUEntityGetAttributeDictionary, (Ref, const char *, Ref *)) \
    X(Result, SUTypedValueCreate, (Ref *)) \
    X(Result, SUTypedValueSetString, (Ref, const char *)) \
    X(Result, SUTypedValueRelease, (Ref *)) \
    X(Result, SUAttributeDictionarySetValue, (Ref, const char *, Ref)) \
    X(Result, SUEntitiesAddGroup, (Ref, Ref)) \
    X(Result, SULayerCreate, (Ref *)) \
    X(Result, SULayerSetName, (Ref, const char *)) \
    X(Result, SUModelAddLayers, (Ref, size_t, const Ref *)) \
    X(Result, SUDrawingElementSetLayer, (Ref, Ref)) \
    X(Result, SUMaterialCreate, (Ref *)) \
    X(Result, SUMaterialSetName, (Ref, const char *)) \
    X(Result, SUModelAddMaterials, (Ref, size_t, const Ref *)) \
    X(Result, SUDrawingElementSetMaterial, (Ref, Ref)) \
    X(Result, SUGeometryInputCreate, (Ref *)) \
    X(Result, SUGeometryInputRelease, (Ref *)) \
    X(Result, SUGeometryInputSetVertices, (Ref, size_t, const Point *)) \
    X(Result, SUGeometryInputAddEdge, (Ref, size_t, size_t, size_t *)) \
    X(Result, SUGeometryInputAddCurve, (Ref, size_t, const size_t *, size_t *)) \
    X(Result, SULoopInputCreate, (Ref *)) \
    X(Result, SULoopInputAddVertexIndex, (Ref, size_t)) \
    X(Result, SULoopInputRelease, (Ref *)) \
    X(Result, SUGeometryInputAddFace, (Ref, Ref *, size_t *)) \
    X(Result, SUEntitiesFill, (Ref, Ref, bool))

#define DECLARE(ret, name, args) static ret (*name) args;
SYMBOLS(DECLARE)

enum { STATUS, INSPECT, GENERATE };
enum { SDK_MAJOR, SDK_MINOR, MODEL_MAJOR, MODEL_MINOR, MODEL_BUILD, LOAD_STATUS,
       FACES, EDGES, GROUPS, INSTANCES, TAGS, MATERIALS, SCENES, COMPONENT_DEFS, GROUP_DEFS,
       ROOT_FACES, ROOT_EDGES, ROOT_GROUPS, ROOT_INSTANCES, HAS_BOUNDS, FIELD_COUNT };
enum { PATH_CAP = 32768, MAX_DEPTH = 16, MAX_STYLES = 4096 };
typedef struct { char name[256]; Ref value; } Style;
typedef struct { Style items[MAX_STYLES]; size_t count; } Collection;
static Collection tags, materials;
static HMODULE sdk;
static bool initialized;
static Ref model, levels[MAX_DEPTH + 1], input, loop_input;
static Ref typed_value;
static int mode, load_status;
static size_t expected_faces, expected_groups;
static WCHAR destination[PATH_CAP], staging_dir[PATH_CAP], staging_file[PATH_CAP];
static char issue[256];

static int failure(const char *what, int code) {
    if (code) snprintf(issue, sizeof issue, "%s (%d)", what, code);
    else snprintf(issue, sizeof issue, "%s", what);
    return 1;
}

#define CHECK(call) do { Result rc = (call); if (rc) return failure(#call, rc); } while (0)
#define LOAD(ret, name, args) \
    name = (ret (*) args)GetProcAddress(sdk, #name); \
    if (!name) return failure("Missing SDK symbol " #name, 0);

static int utf8(const WCHAR *w, char *out, size_t cap) {
    return WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, w, -1, out, (int)cap, NULL, NULL);
}

uint64_t skp_offline_executable(char *out, size_t cap) {
    WCHAR name[PATH_CAP];
    DWORD len = GetModuleFileNameW(NULL, name, PATH_CAP);
    if (!len || len >= PATH_CAP) return 0;
    int n = utf8(name, out, cap);
    return n ? (uint64_t)(n - 1) : 0;
}

uint64_t skp_offline_error(char *out, size_t cap) {
    size_t n = strlen(issue);
    if (n > cap) n = cap;
    memcpy(out, issue, n);
    return n;
}

static bool local_path(const WCHAR *p) {
    return ((p[0] >= L'A' && p[0] <= L'Z') || (p[0] >= L'a' && p[0] <= L'z')) &&
           p[1] == L':' && (p[2] == L'\\' || p[2] == L'/') && !wcschr(p + 2, L':');
}

static int open_model(const char *path) {
    load_status = -1;
    CHECK(SUModelCreateFromFileWithStatus(&model, path, &load_status));
    if (load_status != 0 && (mode != INSPECT || load_status != 1))
        return failure("Unsafe model load status", load_status);
    return 0;
}

int skp_offline_begin(int action, const char *path, size_t len) {
    mode = action;
    WCHAR dll[PATH_CAP];
    DWORD n = GetEnvironmentVariableW(L"SKETCHUP_SDK_DLL", dll, PATH_CAP);
    if (!n || n >= PATH_CAP || !local_path(dll))
        return failure("Set SKETCHUP_SDK_DLL to the absolute path of a licensed Windows x64 SDK SketchUpAPI.dll", 0);
    for (WCHAR *p = dll; *p; ++p) if (*p == L'/') *p = L'\\';
    if (_wcsicmp(wcsrchr(dll, L'\\') + 1, L"SketchUpAPI.dll"))
        return failure("SKETCHUP_SDK_DLL must name SketchUpAPI.dll", 0);
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
    sdk = LoadLibraryExW(dll, NULL, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!sdk) return failure("SDK load failed. Check path, SketchUpCommonPreferences.dll and the x64 VC runtime", (int)GetLastError());
    SYMBOLS(LOAD)
    SUInitialize();
    initialized = true;
    if (mode == STATUS) return 0;
    if (!len || len > PATH_CAP * 3 || memchr(path, 0, len)) return failure("Invalid SKP path", 0);
    WCHAR wanted[PATH_CAP];
    int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, (int)len, wanted, PATH_CAP - 1);
    wanted[size] = 0;
    if (size < 7 || !local_path(wanted) || _wcsicmp(wanted + size - 4, L".skp"))
        return failure("Expected an absolute local .skp path", 0);
    DWORD count = GetFullPathNameW(wanted, PATH_CAP, destination, NULL);
    if (!count || count >= PATH_CAP - 64) return failure("Invalid SKP path length", 0);
    if (mode == INSPECT) {
        char file[PATH_CAP * 3];
        if (!utf8(destination, file, sizeof file)) return failure("Invalid Unicode path", 0);
        return open_model(file);
    }
    if (mode != GENERATE) return failure("Invalid worker action", 0);
    if (GetFileAttributesW(destination) != INVALID_FILE_ATTRIBUTES || GetLastError() != ERROR_FILE_NOT_FOUND)
        return failure("A new destination in an existing writable directory is required", 0);
    CHECK(SUModelCreate(&model));
    CHECK(SUModelGetEntities(model, &levels[0]));
    return 0;
}

static int assign(Ref group, const char *name, size_t len, bool tag) {
    if (!len) return 0;
    Collection *set = tag ? &tags : &materials;
    if (len >= sizeof set->items[0].name || memchr(name, 0, len)) return failure("Invalid tag or material name", 0);
    size_t i = 0;
    for (; i < set->count; ++i)
        if (strlen(set->items[i].name) == len && !memcmp(set->items[i].name, name, len)) break;
    if (i == MAX_STYLES) return failure("Too many tags or materials", 0);
    Style *record = &set->items[i];
    if (i == set->count) {
        memcpy(record->name, name, len);
        if (tag) {
            CHECK(SULayerCreate(&record->value));
            CHECK(SULayerSetName(record->value, record->name));
            CHECK(SUModelAddLayers(model, 1, &record->value));
        } else {
            CHECK(SUMaterialCreate(&record->value));
            CHECK(SUMaterialSetName(record->value, record->name));
            CHECK(SUModelAddMaterials(model, 1, &record->value));
        }
        ++set->count;
    }
    Ref drawing = SUGroupToDrawingElement(group);
    if (tag) CHECK(SUDrawingElementSetLayer(drawing, record->value));
    else CHECK(SUDrawingElementSetMaterial(drawing, record->value));
    return 0;
}

static int set_parameters(Ref group, const char *data, size_t n) {
    Ref dictionary = {0};
    CHECK(SUEntityGetAttributeDictionary(SUGroupToEntity(group), "SketchupMCP", &dictionary));
    CHECK(SUTypedValueCreate(&typed_value));
    char *text = malloc(n + 1);
    if (!text) return failure("Cannot allocate parameter string", 0);
    memcpy(text, data, n);
    text[n] = 0;
    Result result = SUTypedValueSetString(typed_value, text);
    free(text);
    if (result) return failure("Cannot encode group parameters", result);
    CHECK(SUAttributeDictionarySetValue(dictionary, "parameters", typed_value));
    CHECK(SUTypedValueRelease(&typed_value));
    return 0;
}

int skp_offline_group(uint64_t depth, const char *name, size_t n, const char *tag, size_t t,
                      const char *material, size_t m, const double *matrix, size_t length,
                      const char *parameters, size_t bytes) {
    if (mode != GENERATE || depth >= MAX_DEPTH || !levels[depth].p || n >= 256 || memchr(name, 0, n))
        return failure("Invalid group name or parent", 0);
    Ref group = {0};
    CHECK(SUGroupCreate(&group));
    CHECK(SUEntitiesAddGroup(levels[depth], group));
    if (n) {
        char label[256] = {0};
        memcpy(label, name, n);
        CHECK(SUGroupSetName(group, label));
    }
    if (length) {
        if (length != 16) return failure("Expected a 4x4 transformation", 0);
        Matrix transform;
        memcpy(transform.values, matrix, sizeof transform.values);
        CHECK(SUGroupSetTransform(group, &transform));
    }
    if (assign(group, tag, t, true) || assign(group, material, m, false)) return 1;
    if (bytes && set_parameters(group, parameters, bytes)) return 1;
    levels[depth + 1] = (Ref){0};
    CHECK(SUGroupGetEntities(group, &levels[depth + 1]));
    ++expected_groups;
    return 0;
}

// SUEntitiesFill may infer faces from coplanar edge loops. A curve operation
// owns a fresh group and should produce only the requested wire geometry.
static int remove_inferred_faces(Ref entities) {
    size_t n = 0, actual = 0;
    CHECK(SUEntitiesGetNumFaces(entities, &n));
    if (!n) return 0;
    Ref *list = calloc(n, sizeof(Ref));
    if (!list) return failure("Cannot allocate curve face list", 0);
    Result r = SUEntitiesGetFaces(entities, n, list, &actual);
    if (!r && actual == n) {
        for (size_t i = 0; i < n; ++i) list[i] = SUFaceToEntity(list[i]);
        r = SUEntitiesErase(entities, n, list);
    }
    free(list);
    if (r || actual != n) return failure("Cannot remove inferred curve faces", r);
    return 0;
}

int skp_offline_fill(uint64_t depth, const double *xyz, size_t length, const uint64_t *loops, size_t count) {
    if (mode != GENERATE || depth >= MAX_DEPTH || !levels[depth + 1].p ||
        length < 6 || length % 3 || !count) return failure("Invalid geometry buffer", 0);
    CHECK(SUGeometryInputCreate(&input));
    CHECK(SUGeometryInputSetVertices(input, length / 3, (const Point *)xyz));
    size_t edge_count = 0;
    for (size_t i = 0; i < count;) {
        size_t n = loops[i++], index = 0;
        if (n < 2 || n > count - i) return failure("Invalid contour length", 0);
        for (size_t j = 0; j < n; ++j)
            if (loops[i + j] >= length / 3) return failure("Invalid vertex index", 0);
        if (n == 2) {
            CHECK(SUGeometryInputAddEdge(input, loops[i], loops[i + 1], &index));
            if (index != edge_count++) return failure("Unexpected SDK edge order", 0);
        } else {
            CHECK(SULoopInputCreate(&loop_input));
            for (size_t j = 0; j < n; ++j)
                CHECK(SULoopInputAddVertexIndex(loop_input, loops[i + j]));
            CHECK(SUGeometryInputAddFace(input, &loop_input, &index));
            loop_input = (Ref){0};
            ++expected_faces;
        }
        i += n;
    }
    if (edge_count > 1) {
        size_t *indices = calloc(edge_count, sizeof(size_t));
        if (!indices) return failure("Cannot allocate curve edges", 0);
        for (size_t i = 0; i < edge_count; ++i) indices[i] = i;
        Result result = SUGeometryInputAddCurve(input, edge_count, indices, NULL);
        free(indices);
        if (result) return failure("Cannot create curve", result);
    }
    Ref entities = levels[depth + 1];
    CHECK(SUEntitiesFill(entities, input, true));
    CHECK(SUGeometryInputRelease(&input));
    if (edge_count) {
        if (remove_inferred_faces(entities)) return 1;
        size_t actual = 0;
        CHECK(SUEntitiesGetNumEdges(entities, false, &actual));
        if (actual != edge_count) return failure("SDK merged or dropped curve edges", 0);
    }
    return 0;
}

static int count_entities(Ref entities, uint64_t *stats) {
    size_t f, e, g, i;
    CHECK(SUEntitiesGetNumFaces(entities, &f));
    CHECK(SUEntitiesGetNumEdges(entities, false, &e));
    CHECK(SUEntitiesGetNumGroups(entities, &g));
    CHECK(SUEntitiesGetNumInstances(entities, &i));
    stats[FACES] += f;
    stats[EDGES] += e;
    stats[GROUPS] += g;
    stats[INSTANCES] += i;
    return 0;
}

static int count_definitions(uint64_t *stats, bool groups) {
    size_t n = stats[groups ? GROUP_DEFS : COMPONENT_DEFS];
    if (!n) return 0;
    if (n > 1000000) return failure("Too many definitions to inspect", 0);
    Ref *list = calloc(n, sizeof(Ref));
    if (!list) return failure("Cannot allocate definition list", 0);
    size_t actual = 0;
    Result r = groups ? SUModelGetGroupDefinitions(model, n, list, &actual)
                      : SUModelGetComponentDefinitions(model, n, list, &actual);
    int err = r || n != actual ? failure("Cannot enumerate model definitions", r) : 0;
    for (size_t i = 0; !err && i < n; ++i) {
        Ref entities = {0};
        r = SUComponentDefinitionGetEntities(list[i], &entities);
        err = r ? failure("Cannot read definition entities", r) : count_entities(entities, stats);
    }
    free(list);
    return err;
}

static int measure(uint64_t *stats, double *bounds) {
    Ref root = {0};
    int major, minor, build;
    CHECK(SUModelGetVersion(model, &major, &minor, &build));
    stats[MODEL_MAJOR] = major;
    stats[MODEL_MINOR] = minor;
    stats[MODEL_BUILD] = build;
    stats[LOAD_STATUS] = load_status;
    CHECK(SUModelGetNumLayers(model, &stats[TAGS]));
    CHECK(SUModelGetNumMaterials(model, &stats[MATERIALS]));
    CHECK(SUModelGetNumScenes(model, &stats[SCENES]));
    CHECK(SUModelGetNumComponentDefinitions(model, &stats[COMPONENT_DEFS]));
    CHECK(SUModelGetNumGroupDefinitions(model, &stats[GROUP_DEFS]));
    CHECK(SUModelGetEntities(model, &root));
    if (count_entities(root, stats)) return 1;
    memcpy(&stats[ROOT_FACES], &stats[FACES], 4 * sizeof(uint64_t));
    if (count_definitions(stats, true) || count_definitions(stats, false)) return 1;
    if (stats[ROOT_EDGES] || stats[ROOT_INSTANCES] || stats[ROOT_GROUPS]) {
        Bounds box;
        CHECK(SUEntitiesGetBoundingBox(root, &box));
        for (int i = 0; i < 3; ++i) {
            if (!isfinite(box.low.xyz[i]) || !isfinite(box.high.xyz[i]) || box.low.xyz[i] > box.high.xyz[i])
                return failure("Invalid bounds returned by the SDK", 0);
            bounds[i] = box.low.xyz[i] * 25.4;
            bounds[i + 3] = box.high.xyz[i] * 25.4;
        }
        stats[HAS_BOUNDS] = 1;
    }
    return 0;
}

static int save_and_reopen(void) {
    WCHAR temp[PATH_CAP];
    int len = (int)(wcsrchr(destination, L'\\') - destination + 1);
    swprintf(temp, PATH_CAP, L"%.*ls.skp-mcp-%lu-%llu", len, destination,
             GetCurrentProcessId(), (unsigned long long)GetTickCount64());
    if (!CreateDirectoryW(temp, NULL)) return failure("Cannot reserve staging directory", (int)GetLastError());
    wcscpy_s(staging_dir, PATH_CAP, temp);
    swprintf(staging_file, PATH_CAP, L"%ls\\model.skp", temp);
    char file[PATH_CAP * 3];
    if (!utf8(staging_file, file, sizeof file)) return failure("Invalid staging path", 0);
    CHECK(SUModelSaveToFile(model, file));
    CHECK(SUModelRelease(&model));
    return open_model(file);
}

int skp_offline_finish(uint64_t *stats, size_t n, double *bounds, size_t length) {
    if (!initialized || n != FIELD_COUNT || length != 6) return failure("Invalid SDK state", 0);
    memset(stats, 0, n * sizeof(uint64_t));
    SUGetAPIVersion(&stats[SDK_MAJOR], &stats[SDK_MINOR]);
    if (mode == STATUS) return 0;
    if (mode == GENERATE && save_and_reopen()) return 1;
    if (measure(stats, bounds)) return 1;
    CHECK(SUModelRelease(&model));
    if (mode == GENERATE) {
        if (!expected_groups || stats[GROUPS] != expected_groups || stats[FACES] != expected_faces ||
            !stats[EDGES] || !stats[HAS_BOUNDS]) return failure("Reopened geometry differs from the planned groups and faces", 0);
        // A competing writer can win after preflight. Never replace its file.
        if (!MoveFileExW(staging_file, destination, MOVEFILE_WRITE_THROUGH))
            return failure("Cannot publish new SKP without overwriting", (int)GetLastError());
        staging_file[0] = 0;
    }
    return 0;
}

void skp_offline_close(void) {
    if (typed_value.p) SUTypedValueRelease(&typed_value);
    if (loop_input.p) SULoopInputRelease(&loop_input);
    if (input.p) SUGeometryInputRelease(&input);
    if (model.p) SUModelRelease(&model);
    if (initialized) SUTerminate();
    if (sdk) FreeLibrary(sdk);
    if (*staging_file) DeleteFileW(staging_file);
    if (*staging_dir) RemoveDirectoryW(staging_dir);
}
