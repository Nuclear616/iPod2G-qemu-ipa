/* Stands in for iOS's libiconv while it_packages installs packages. The restore RAM disk has every other library that
 * dpkg, bash and their helpers link. They only convert the text of other languages with it, and do without when it
 * can't: that is what this one answers. */
#include <errno.h>
#include <stddef.h>

void *iconv_open(const char *to, const char *from)
{
    (void)to, (void)from;
    errno = EINVAL;
    return (void *)-1;
}

size_t iconv(void *converter, char **in, size_t *in_left, char **out, size_t *out_left)
{
    (void)converter, (void)in, (void)in_left, (void)out, (void)out_left;
    errno = EBADF;
    return (size_t)-1;
}

int iconv_close(void *converter)
{
    (void)converter;
    return 0;
}
