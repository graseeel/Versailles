// What is left of versailles_win_native.h that the shared code uses on Linux: programs, files and the voice of the system.
#define _GNU_SOURCE
#include "versailles_win_native.h"

#include <fcntl.h>
#include <gio/gio.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <unistd.h>

void versailles_win_free(void *memory) { free(memory); }

// --------------------------------------------------------------- programs ----

typedef struct {
    pthread_t thread;
    pthread_mutex_t mutex;
    char **arguments;
    char *folder;
    pid_t pid;
    int stopped;
    int code; // -1 while it runs
} Tool;

// The program ends with the thread that started it, and so with the app: this one lives for as long as it does.
static void *run_tool(void *data) {
    Tool *tool = data;
    const pid_t own = getpid();
    pthread_mutex_lock(&tool->mutex);
    // It may have been given up before this thread had its turn.
    const pid_t pid = tool->pid = tool->stopped ? -1 : fork();
    pthread_mutex_unlock(&tool->mutex);
    if (pid == 0) {
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        const int nothing = open("/dev/null", O_RDWR);
        if (getppid() != own || nothing < 0 || chdir(tool->folder) != 0) _exit(127);
        for (int file = 0; file < 3; ++file) dup2(nothing, file);
        close_range(3, ~0U, 0);
        execvp(tool->arguments[0], tool->arguments);
        _exit(127);
    }
    siginfo_t ended;
    // Its number stays its own until it is taken note of, so that nobody else is stopped in its place.
    if (pid > 0) while (waitid(P_PID, (id_t)pid, &ended, WEXITED | WNOWAIT) != 0 && errno == EINTR) {}
    pthread_mutex_lock(&tool->mutex);
    int status = 0;
    const int known = pid > 0 && waitpid(pid, &status, 0) == pid;
    tool->pid = 0;
    tool->code = known && WIFEXITED(status) ? WEXITSTATUS(status) : 255;
    pthread_mutex_unlock(&tool->mutex);
    return NULL;
}

static void free_tool(Tool *tool) {
    g_strfreev(tool->arguments);
    g_free(tool->folder);
    pthread_mutex_destroy(&tool->mutex);
    g_free(tool);
}

void *versailles_win_tool_start(const char *program, const char *arguments, const char *folder) {
    if (!program || !arguments || !folder) return NULL;
    // The names are the ones Windows gives: "curl.exe".
    char *name = g_strndup(program, g_str_has_suffix(program, ".exe") ? strlen(program) - 4 : strlen(program));
    char *line = g_strconcat(name, " ", arguments, NULL);
    Tool *tool = g_new0(Tool, 1);
    tool->code = -1;
    tool->folder = g_strdup(folder);
    pthread_mutex_init(&tool->mutex, NULL);
    char *found = g_find_program_in_path(name);
    const int started = found && g_shell_parse_argv(line, NULL, &tool->arguments, NULL)
        && pthread_create(&tool->thread, NULL, run_tool, tool) == 0;
    g_free(found);
    g_free(name);
    g_free(line);
    if (started) return tool;
    free_tool(tool);
    return NULL;
}

int versailles_win_tool_wait(void *handle, int wait_ms) {
    Tool *tool = handle;
    if (!tool) return 255;
    for (;;) {
        pthread_mutex_lock(&tool->mutex);
        const int code = tool->code;
        pthread_mutex_unlock(&tool->mutex);
        if (code >= 0 || wait_ms <= 0) return code;
        usleep(10000);
        wait_ms -= 10;
    }
}

void versailles_win_tool_end(void *handle) {
    Tool *tool = handle;
    if (!tool) return;
    pthread_mutex_lock(&tool->mutex);
    tool->stopped = 1;
    if (tool->pid > 0) kill(tool->pid, SIGKILL);
    pthread_mutex_unlock(&tool->mutex);
    pthread_join(tool->thread, NULL);
    free_tool(tool);
}

int versailles_win_sha256(const char *path, char hex[65]) {
    const int file = path ? open(path, O_RDONLY | O_CLOEXEC) : -1;
    if (file < 0) return 0;
    GChecksum *sum = g_checksum_new(G_CHECKSUM_SHA256);
    unsigned char *buffer = g_malloc(1 << 20);
    ssize_t count;
    while ((count = read(file, buffer, 1 << 20)) > 0) g_checksum_update(sum, buffer, count);
    close(file);
    if (count == 0) g_strlcpy(hex, g_checksum_get_string(sum), 65);
    g_free(buffer);
    g_checksum_free(sum);
    return count == 0;
}

// ------------------------------------------------------------------ voice ----

static uint32_t number_at(const uint8_t *bytes) {
    return (uint32_t)bytes[0] | (uint32_t)bytes[1] << 8 | (uint32_t)bytes[2] << 16 | (uint32_t)bytes[3] << 24;
}

// What eSpeak NG, the voice of Ubuntu's own screen reader, writes about a text. It is a program of its own, and the text goes
// through a pipe: every program of the computer may read the arguments of another.
static GBytes *espeak(const char *const *arguments, const char *text) {
    GSubprocess *program = g_subprocess_newv(arguments, G_SUBPROCESS_FLAGS_STDIN_PIPE | G_SUBPROCESS_FLAGS_STDOUT_PIPE | G_SUBPROCESS_FLAGS_STDERR_SILENCE, NULL);
    if (!program) return NULL;
    GBytes *said = g_bytes_new(text, strlen(text)), *answer = NULL;
    const int done = g_subprocess_communicate(program, said, NULL, &answer, NULL, NULL) && g_subprocess_get_successful(program);
    g_bytes_unref(said);
    g_object_unref(program);
    if (done || !answer) return answer;
    g_bytes_unref(answer);
    return NULL;
}

char *versailles_linux_sounds(const char *text, const char *voice, const char *data) {
    if (!text || !voice) return NULL;
    char *path = data ? g_strconcat("--path=", data, NULL) : NULL;
    GBytes *sounds = espeak((const char *const[]){"espeak-ng", "-q", "--ipa", "-v", voice, path, NULL}, text);
    g_free(path);
    if (!sounds) return NULL;
    gsize size = 0;
    const char *bytes = g_bytes_get_data(sounds, &size);
    char *answer = size ? strndup(bytes, size) : NULL;
    g_bytes_unref(sounds);
    return answer;
}

int versailles_win_sapi_synthesize(const char *text, const char *locale, int16_t **out_samples, size_t *out_count, int *out_rate) {
    if (!text || !*text || !out_samples || !out_count || !out_rate) return 1;
    *out_samples = NULL;
    *out_count = 0;
    *out_rate = 0;
    char *voice = g_ascii_strdown(locale && *locale ? locale : "en", -1);
    // Portuguese alone is Portugal's there. A region it does not have falls to its language.
    static const char *const regions[] = {"pt-br", "en-us", "en-gb", "fr-be", "fr-ch", "es-419", NULL};
    if (g_str_equal(voice, "pt")) { g_free(voice); voice = g_strdup("pt-br"); }
    else if (!g_strv_contains(regions, voice)) voice[strcspn(voice, "-_")] = 0;

    GBytes *sound = espeak((const char *const[]){"espeak-ng", "-v", voice, "-s", "165", "--stdin", "--stdout", NULL}, text);
    g_free(voice);

    int result = 3;
    gsize size = 0;
    const uint8_t *bytes = sound ? g_bytes_get_data(sound, &size) : NULL;
    // Its header, always the same 44 bytes, says no real length: it did not know it yet.
    if (bytes && size > 46 && memcmp(bytes, "RIFF", 4) == 0 && bytes[22] == 1 && bytes[34] == 16) {
        const size_t count = (size - 44) / 2;
        int16_t *samples = malloc(count * sizeof *samples);
        if (samples) {
            memcpy(samples, bytes + 44, count * sizeof *samples);
            *out_samples = samples;
            *out_count = count;
            *out_rate = (int)number_at(bytes + 24);
            result = 0;
        }
    }
    if (sound) g_bytes_unref(sound);
    return result;
}
