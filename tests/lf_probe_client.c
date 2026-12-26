// Minimal LingoFuse C client probe for zsd_lf_service.
// Build: cl /nologo /I..\LF lf_probe_client.c ..\LF\LingoFuse.c /Fe:lf_probe_client.exe
#include "LingoFuse.h"
#include <stdio.h>
#include <string.h>
#include <windows.h>

int main(int argc, char** argv) {
    const char* endpoint = argc > 1 ? argv[1] : "ipc:zsd";
    const char* app = argc > 2 ? argv[2] : "ZSD";
    const char* api = argc > 3 ? argv[3] : "info";
    const char* body = argc > 4 ? argv[4] : "{}";
    if (!LF_LoadLibrary()) { printf("load library failed\n"); return 3; }
    LF_SetOption("Quiet", "True");
    LF_ResetPrepare();
    TAppHnd a = LF_CreateApp("ProbeClient", "lf probe");
    if (LF_PrepareClient(endpoint, a) < 0) { printf("prepareclient failed\n"); return 4; }
    int r = LF_PrepareDone();
    printf("prepareDone=%d\n", r);
    for (int i = 0; i < 100; ++i) {
        if (LF_CheckApi(app, api)) { printf("api present after %d ms\n", i * 50); break; }
        Sleep(50);
    }
    TDataHnd h = LF_CreateData(api);
    LF_WriteStringBytes(h, body, (int64_t)strlen(body));
    uint64_t t0 = GetTickCount64();
    TDataHnd res = LF_Call(app, h, 60000);
    printf("call took %llu ms, res=%p\n", (unsigned long long)(GetTickCount64() - t0), (void*)res);
    if (res) {
        int64_t n = LF_GetSize(res);
        if (n > 0) {
            char* buf = (char*)malloc((size_t)n + 2);
            int64_t got = LF_ReadStringBytes(res, buf, n + 1);
            if (got < 0) got = 0;
            buf[got] = 0;
            printf("RESP(%lld): %.400s\n", (long long)n, buf);
            free(buf);
        } else {
            printf("empty response\n");
        }
        LF_FreeData(res);
    }
    LF_FreeData(h);
    LF_ExitMainThread();
    LF_Shutdown();
    LF_FreeApp(a);
    LF_FreeLibrary();
    return 0;
}