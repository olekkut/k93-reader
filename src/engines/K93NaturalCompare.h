#ifndef K93_NATURAL_COMPARE_H
#define K93_NATURAL_COMPARE_H

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Natural numeric string comparison ("page2.jpg" < "page10.jpg").
 * Case-sensitive ASCII comparison with numeric runs compared by numeric value
 * (leading-zero tie-breaker ensures strict weak ordering).
 * Returns < 0 if a < b, 0 if equal, > 0 if a > b.
 */
int k93_natural_compare(const char *a, const char *b);

/* Case-insensitive natural numeric comparison (used for CBZ page ordering). */
int k93_natural_compare_ci(const char *a, const char *b);

/*
 * Returns 1 if filename is a supported CBZ image entry (.jpg, .jpeg, .png, .gif, .bmp, .webp)
 * and NOT a macOS resource fork / hidden metadata entry (__MACOSX/, ._*).
 * Returns 0 otherwise.
 */
int k93_is_cbz_image_filename(const char *filename);

#ifdef __cplusplus
}
#endif

#endif /* K93_NATURAL_COMPARE_H */
