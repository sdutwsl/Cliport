// Run only against the private Xvfb started by bundle.py.
#include <X11/Xlib.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>

int main(int argc, char **argv) {
    if (argc != 3 || argv[1][0] != ':') return 2;
    Display *d = XOpenDisplay(argv[1]);
    if (!d) return 3;
    Window root, parent, *children = NULL;
    unsigned count = 0;
    if (!XQueryTree(d, DefaultRootWindow(d), &root, &parent, &children, &count)) return 4;
    int visible = 0;
    for (unsigned i = 0; i < count; ++i) {
        char *name = NULL;
        XWindowAttributes attrs;
        if (XFetchName(d, children[i], &name) && name && !strcasecmp(name, "Cliport") &&
            XGetWindowAttributes(d, children[i], &attrs) && attrs.map_state == IsViewable) {
            ++visible;
            if (!strcmp(argv[2], "close")) {
                XEvent event = {0};
                event.xclient.type = ClientMessage;
                event.xclient.window = children[i];
                event.xclient.message_type = XInternAtom(d, "WM_PROTOCOLS", False);
                event.xclient.format = 32;
                event.xclient.data.l[0] = XInternAtom(d, "WM_DELETE_WINDOW", False);
                event.xclient.data.l[1] = CurrentTime;
                if (!XSendEvent(d, children[i], False, NoEventMask, &event)) return 5;
            }
        }
        if (name) XFree(name);
    }
    if (children) XFree(children);
    XCloseDisplay(d);
    printf("%d\n", visible);
    return 0;
}
