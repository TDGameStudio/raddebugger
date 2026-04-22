// hello_debug.c - Test program for raddbg CLI mode testing
//
// Build (from x64 Native Tools Command Prompt):
//   cl /Zi /Od /Fe:hello_debug.exe hello_debug.c
//
// This program is designed to provide useful debugging scenarios:
// - Breakpoints on specific lines
// - Local variable inspection
// - Function stepping (step into / step over / step out)
// - Loop iteration
// - Pointer and array inspection
// - Multiple threads (future)

#include <stdio.h>
#include <string.h>

int add(int a, int b)
{
    int result = a + b;   // breakpoint: step into target
    return result;
}

int factorial(int n)
{
    if(n <= 1) return 1;
    return n * factorial(n - 1);  // recursive call for call stack testing
}

typedef struct
{
    char name[64];
    int  age;
    float score;
} Student;

void fill_student(Student *s, const char *name, int age, float score)
{
    strncpy(s->name, name, sizeof(s->name) - 1);
    s->name[sizeof(s->name) - 1] = '\0';
    s->age = age;
    s->score = score;
}

void print_student(const Student *s)
{
    printf("  name=%s age=%d score=%.1f\n", s->name, s->age, s->score);
}

int main(int argc, char **argv)
{
    printf("[hello_debug] started. pid=%d\n", _getpid());

    //--- basic variables ---
    int x = 10;
    int y = 20;
    int z = add(x, y);                  // line ~56: good breakpoint target
    printf("[hello_debug] add(%d, %d) = %d\n", x, y, z);

    //--- loop ---
    int sum = 0;
    for(int i = 0; i < 5; i++)
    {
        sum += i;                        // line ~62: loop breakpoint target
        printf("[hello_debug] loop i=%d sum=%d\n", i, sum);
    }

    //--- recursion (call stack depth) ---
    int fact5 = factorial(5);            // line ~67: step-into target
    printf("[hello_debug] factorial(5) = %d\n", fact5);

    //--- struct / pointer ---
    Student students[3];
    fill_student(&students[0], "Alice",   20, 95.5f);
    fill_student(&students[1], "Bob",     21, 87.3f);
    fill_student(&students[2], "Charlie", 22, 91.0f);

    printf("[hello_debug] students:\n");
    for(int i = 0; i < 3; i++)
    {
        print_student(&students[i]);     // line ~78: struct inspection target
    }

    //--- wait point for attach testing ---
    if(argc > 1 && strcmp(argv[1], "--wait") == 0)
    {
        printf("[hello_debug] waiting for debugger... press Enter to continue.\n");
        getchar();
    }

    printf("[hello_debug] done.\n");
    return 0;
}
