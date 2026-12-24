// The libraries every GNOME desktop already has: the bus the programs talk through, the keyring, and pictures.
#include <libintl.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <libsecret/secret.h>
#include <png.h>
#include <turbojpeg.h>

// The C library shows it only to who defines _GNU_SOURCE, which a module cannot.
extern int memfd_create(const char *name, unsigned int flags);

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
