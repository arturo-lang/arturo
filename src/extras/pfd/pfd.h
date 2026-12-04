#ifndef __PFD_H
#define __PFD_H

#ifdef __cplusplus
extern "C" {
#endif

extern void pfd_notification(const char* title, const char* message, int ic);
extern int pfd_message(const char* title, const char* message, int tp, int ic);
extern char* pfd_select_folder(const char* title, const char* path);
extern char* pfd_select_file(const char* title, const char* path, const char* filters, int multiple);
extern char* pfd_save_file(const char* title, const char* path, const char* filters);
extern char* pfd_input(const char* title, const char* message, const char* default_value, int hidden, int* ok);
extern char* pfd_color(const char* title, const char* default_color, int* ok);
extern void pfd_free(char* str);

#ifdef __cplusplus
}
#endif

#endif
