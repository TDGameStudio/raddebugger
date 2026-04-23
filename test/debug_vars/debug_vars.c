// debug_vars.c - Test program for raddbg CLI variable inspection and control testing
//
// Build (from x64 Native Tools Command Prompt):
//   cl /Zi /Od /Fe:debug_vars.exe debug_vars.c
//
// Scenarios covered:
//   - Global / static / local variable inspection
//   - Linked list (pointer chain) traversal
//   - Multi-threaded execution (list_threads / select_thread)
//   - Deep call stack (select_frame)
//   - Volatile wait loop (halt / restart testing)
//   - Large buffer (read_memory testing)

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <process.h>

//--- global / static variables for eval testing ---
volatile int g_wait = 1;
int g_counter = 100;
static int s_value = 42;
double g_pi = 3.14159265358979;
char g_message[64] = "hello from debug_vars";

//--- linked list for pointer/memory testing ---
typedef struct Node {
    int val;
    struct Node *next;
} Node;

static Node *build_list(int count)
{
    Node *head = NULL;
    for(int i = count - 1; i >= 0; i--)
    {
        Node *n = (Node *)malloc(sizeof(Node));
        n->val = (i + 1) * 10;
        n->next = head;
        head = n;
    }
    return head;
}

static void free_list(Node *head)
{
    while(head)
    {
        Node *tmp = head;
        head = head->next;
        free(tmp);
    }
}

//--- deep call stack for select_frame testing ---
volatile int g_deep_reached = 0;

void deep_call(int depth, int accumulator)
{
    int local_depth = depth;
    int local_acc = accumulator + depth;
    if(depth <= 1)
    {
        g_deep_reached = 1;
        // breakpoint target: deepest frame
        // At this point the stack has `depth` frames of deep_call
        printf("[debug_vars] deep_call bottom: acc=%d\n", local_acc);
        return;
    }
    deep_call(depth - 1, local_acc);
}

//--- worker thread for multi-thread testing ---
volatile int g_thread_ready = 0;
volatile int g_thread_exit = 0;
int g_thread_counter = 0;

DWORD WINAPI worker_thread(LPVOID param)
{
    int thread_id = (int)(intptr_t)param;
    g_thread_ready = 1;
    printf("[debug_vars] worker thread %d started (tid=%lu)\n", thread_id, GetCurrentThreadId());

    while(!g_thread_exit)
    {
        g_thread_counter++;
        Sleep(50);
    }

    printf("[debug_vars] worker thread %d exiting, counter=%d\n", thread_id, g_thread_counter);
    return 0;
}

//--- large buffer for read_memory testing ---
unsigned char g_buffer[256];

static void fill_buffer(void)
{
    for(int i = 0; i < 256; i++)
        g_buffer[i] = (unsigned char)i;
}

int main(int argc, char **argv)
{
    printf("[debug_vars] started. pid=%d\n", _getpid());

    //--- Phase 1: globals and linked list ---
    fill_buffer();
    Node *list = build_list(5); // 10 -> 20 -> 30 -> 40 -> 50

    int local_x = 123;
    float local_f = 2.718f;
    int local_arr[4] = {11, 22, 33, 44};

    printf("[debug_vars] globals: g_counter=%d s_value=%d g_pi=%.5f\n", g_counter, s_value, g_pi);
    printf("[debug_vars] list head val=%d\n", list->val);
    printf("[debug_vars] local_x=%d local_f=%.3f\n", local_x, local_f);

    //--- Phase 2: deep call stack ---
    deep_call(8, 0);
    printf("[debug_vars] deep_call done, g_deep_reached=%d\n", g_deep_reached);

    //--- Phase 3: multi-thread ---
    HANDLE hThread = CreateThread(NULL, 0, worker_thread, (LPVOID)1, 0, NULL);
    while(!g_thread_ready) Sleep(10);
    printf("[debug_vars] worker thread is ready\n");

    //--- Phase 4: volatile wait loop (for halt testing) ---
    printf("[debug_vars] entering wait loop (g_wait=%d)...\n", g_wait);
    while(g_wait)
    {
        g_counter++;
        Sleep(50);
    }
    printf("[debug_vars] wait loop exited, g_counter=%d\n", g_counter);

    //--- cleanup ---
    g_thread_exit = 1;
    WaitForSingleObject(hThread, 5000);
    CloseHandle(hThread);
    free_list(list);

    printf("[debug_vars] done.\n");
    return 0;
}
