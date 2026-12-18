// libgit2's options are set with a C function of variable arguments, which Swift can't call.
// The app's bridging header (project.yml).
#include <git2.h>

/// Milliseconds a server may take to accept a connection, and to answer once connected.
static inline void zadur_set_server_timeouts(int connecting, int waiting) {
    git_libgit2_opts(GIT_OPT_SET_SERVER_CONNECT_TIMEOUT, connecting);
    git_libgit2_opts(GIT_OPT_SET_SERVER_TIMEOUT, waiting);
}
