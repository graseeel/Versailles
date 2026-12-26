// The libraries every GNOME desktop already has: the bus the programs talk through, the keyring, and pictures.
#include <libintl.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <libsecret/secret.h>
#include <png.h>
#include <turbojpeg.h>
#include <sys/prctl.h>

// The C library shows it only to who defines _GNU_SOURCE, which a module cannot.
extern int memfd_create(const char *name, unsigned int flags);

// No other program of the person may read the memory or the files of this one, nor take its descriptors, however the system was set up.
static inline void versailles_keep_to_itself(void) { prctl(PR_SET_DUMPABLE, 0, 0, 0, 0); }

// The keyring. Its functions take a list of any length, which Swift cannot call. Each secret has one name; the errors carry
// no secret.
static const SecretSchema versailles_secret_schema = {
    "dev.versailles.Secret", SECRET_SCHEMA_NONE, {{"name", SECRET_SCHEMA_ATTRIBUTE_STRING}, {NULL, 0}}, 0, 0, 0, 0, 0, 0, 0, 0,
};
// Release with secret_password_free. NULL without an error: there is none with that name.
static inline char *versailles_secret_read(const char *name, GError **error) {
    return secret_password_lookup_sync(&versailles_secret_schema, NULL, error, "name", name, NULL);
}
static inline gboolean versailles_secret_write(const char *name, const char *label, const char *secret, GError **error) {
    return secret_password_store_sync(&versailles_secret_schema, SECRET_COLLECTION_DEFAULT, label, secret, NULL, error, "name", name, NULL);
}
static inline gboolean versailles_secret_remove(const char *name, GError **error) {
    return secret_password_clear_sync(&versailles_secret_schema, NULL, error, "name", name, NULL);
}
/// Puts an extension among the ones that are on, in the settings of the shell. 0 when there are none.
static inline int versailles_extension_turn_on(const char *extension) {
    // Asking for settings nobody installed ends the program.
    GSettingsSchema *schema = g_settings_schema_source_lookup(g_settings_schema_source_get_default(), "org.gnome.shell", TRUE);
    if (!schema) return 0;
    g_settings_schema_unref(schema);
    GSettings *shell = g_settings_new("org.gnome.shell");
    gchar **on = g_settings_get_strv(shell, "enabled-extensions");
    int done = 1;
    if (!g_strv_contains((const gchar *const *)on, extension)) {
        const guint count = g_strv_length(on);
        on = g_renew(gchar *, on, count + 2);
        on[count] = g_strdup(extension);
        on[count + 1] = NULL;
        done = g_settings_set_strv(shell, "enabled-extensions", (const gchar *const *)on);
        g_settings_sync();
    }
    g_strfreev(on);
    g_object_unref(shell);
    return done;
}

