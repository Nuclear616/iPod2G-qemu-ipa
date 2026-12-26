/* Finishes what Cydia was asked for on iOS 9, whose system volume can only be read while it runs.
 *
 * This is the restore program of a restore RAM disk (A6Packages in the converter). As a restore does, it mounts the
 * system volume for writing. Then it lets the script there run dpkg on the requests that wait on the data volume, and
 * turns the device off. */
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

extern int reboot(int);
extern int unmount(const char *, int);

#define SYSTEM "/mnt1"
#define DATA SYSTEM "/private/var"
#define SCRIPT "/usr/libexec/cydia/install-queue"

static void halt(const char *result, int code)
{
    printf("PACKAGES %s %d errno=%d\n", result, code, errno);
    sync();
    reboot(0x408); /* RB_HALT | RB_QUICK, as it_initialize does: this still writes everything back */
    for (;;)
        sleep(60);
}

/* What the program returned, or -1 */
static int run(char *const arguments[], const char *root)
{
    static char *const environment[] = {
        "PATH=/usr/sbin:/usr/bin:/sbin:/bin", "HOME=/var/root", "USER=root", "TMPDIR=/tmp", "TERM=dumb",
        "DEBIAN_FRONTEND=noninteractive", "DPKG_DEVICE_IS_OFF=1", 0};
    int status = 0;
    pid_t pid = fork();
    if (!pid) {
        if (!root || (!chroot(root) && !chdir("/")))
            execve(arguments[0], arguments, environment);
        printf("PACKAGES cannot run %s errno=%d\n", arguments[0], errno);
        _exit(127);
    }
    if (pid < 0 || waitpid(pid, &status, 0) != pid || !WIFEXITED(status))
        return -1;
    return WEXITSTATUS(status);
}

int main(void)
{
    /* The scripts of packages use these. A folder is there, but the devices only come with a normal start. */
    static const struct {
        const char *path;
        int major, minor;
    } devices[] = {
        {SYSTEM "/dev/null", 3, 2}, {SYSTEM "/dev/zero", 3, 3}, {SYSTEM "/dev/random", 8, 0},
        {SYSTEM "/dev/urandom", 8, 1}};
    const unsigned count = sizeof(devices) / sizeof(devices[0]);
    struct stat info;
    unsigned i;

    setbuf(stdout, 0);
    setbuf(stderr, 0);
    printf("PACKAGES START\n");
    for (i = 0; i < 120 && (stat("/dev/disk0s1", &info) || stat("/dev/disk0s2", &info)); i++)
        sleep(1);
    mkdir(SYSTEM, 0755);
    char *const mountSystem[] = {"/sbin/mount_hfs", "/dev/disk0s1", SYSTEM, 0};
    char *const mountData[] = {"/sbin/mount_hfs", "/dev/disk0s2", DATA, 0};
    int result = run(mountSystem, 0);
    if (result)
        halt("FAILED: system volume", result);
    result = run(mountData, 0);
    if (result)
        halt("FAILED: data volume", result);

    for (i = 0; i < count; i++) {
        unlink(devices[i].path);
        if (mknod(devices[i].path, S_IFCHR | 0666, makedev(devices[i].major, devices[i].minor)) ||
            chmod(devices[i].path, 0666))
            printf("PACKAGES no %s errno=%d\n", devices[i].path, errno);
    }
    char *const install[] = {"/bin/bash", SCRIPT, 0};
    result = run(install, SYSTEM);
    for (i = 0; i < count; i++)
        unlink(devices[i].path);
    sync();
    errno = 0;
    if (unmount(DATA, 0) || unmount(SYSTEM, 0))
        printf("PACKAGES still in use errno=%d\n", errno);
    errno = 0;
    halt("DONE", result);
    return 1;
}
