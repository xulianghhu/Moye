#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <wchar.h>

typedef int (__cdecl *PythonMain)(int, wchar_t **);

static int unavailable(void) {
    MessageBoxW(NULL, L"无法载入墨叶运行库。请完整解压 Windows x64 版，保留 runtime、Windows 和 Resources 文件夹。",
                L"墨叶", MB_ICONERROR);
    return 1;
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE previous, PWSTR command, int show) {
    wchar_t runtime[32768];
    DWORD n = GetModuleFileNameW(NULL, runtime, ARRAYSIZE(runtime));
    if (!n || n >= ARRAYSIZE(runtime) - 32) return unavailable();
    wchar_t *end = wcsrchr(runtime, L'\\');
    if (!end) return unavailable();
    wcscpy(end, L"\\runtime");
    if (!SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_SYSTEM32 | LOAD_LIBRARY_SEARCH_USER_DIRS) ||
        !AddDllDirectory(runtime)) return unavailable();
    wcscat(runtime, L"\\python313.dll");
    HMODULE dll = LoadLibraryExW(runtime, NULL, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (!dll) return unavailable();
    PythonMain run = (PythonMain)GetProcAddress(dll, "Py_Main");
    if (!run) return unavailable();
    int argc;
    wchar_t **args = CommandLineToArgvW(GetCommandLineW(), &argc);
    if (!args) return unavailable();
    wchar_t **argv = LocalAlloc(LPTR, (argc + 5) * sizeof(*argv));
    if (!argv) return unavailable();
    argv[0] = args[0];
    argv[1] = L"-I";
    argv[2] = L"-B";
    argv[3] = L"-m";
    argv[4] = L"main";
    for (int i = 1; i < argc; ++i) argv[i+4] = args[i];
    int status = run(argc+4, argv);
    LocalFree(argv);
    LocalFree(args);
    return status;
}
