#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

// For public BIMI data only. Returns zero on failure.
size_t DaybreakPublicGET(const char *url, uint8_t *destination, size_t capacity);
bool DaybreakPublicIPv4(uint32_t address);
