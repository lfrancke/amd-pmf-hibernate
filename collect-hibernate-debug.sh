#!/bin/bash
# Collect debug information for AMD PMF hibernate bug report
# Run this script, let it hibernate, and it will collect logs after resume

set -e

OUTPUT_DIR="$HOME/hibernate-debug-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUTPUT_DIR"

TIMESTAMP_LOG="$OUTPUT_DIR/timestamps.log"

log_timestamp() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S.%N')] $1" | tee -a "$TIMESTAMP_LOG"
}

echo "=================================="
echo "AMD PMF Hibernate Debug Collection"
echo "=================================="
echo "Output directory: $OUTPUT_DIR"
echo ""

# Check if running as root
if [ "$EUID" -eq 0 ]; then
    echo "Warning: Running as root. Consider running as normal user."
    SUDO=""
else
    SUDO="sudo"
fi

log_timestamp "Script started"

echo "[1/4] Collecting baseline system information..."

# System info (with error handling)
uname -a > "$OUTPUT_DIR/uname.txt" 2>&1
cat /proc/cpuinfo > "$OUTPUT_DIR/cpuinfo.txt" 2>&1

# PCI info for CCP device
if $SUDO lspci -vvv -s c3:00.2 > "$OUTPUT_DIR/ccp-pci-info.txt" 2>&1; then
    log_timestamp "Collected CCP PCI info"
else
    echo "Note: Could not collect CCP PCI info (device might be at different address)" | tee -a "$OUTPUT_DIR/notes.txt"
fi

# Module information
if lsmod | grep -E '(ccp|amdtee|amd_pmf)' > "$OUTPUT_DIR/loaded-modules.txt" 2>&1; then
    log_timestamp "Collected loaded modules info"
else
    echo "Note: Some modules might not be loaded" | tee -a "$OUTPUT_DIR/notes.txt"
fi

for module in ccp amdtee amd_pmf; do
    if modinfo "$module" > "$OUTPUT_DIR/modinfo-${module}.txt" 2>&1; then
        log_timestamp "Collected modinfo for $module"
    else
        echo "Note: Could not get modinfo for $module" | tee -a "$OUTPUT_DIR/notes.txt"
    fi
done

# Sleep mode configuration
cat /sys/power/mem_sleep > "$OUTPUT_DIR/mem_sleep_config.txt" 2>&1 || echo "N/A" > "$OUTPUT_DIR/mem_sleep_config.txt"
cat /sys/power/state > "$OUTPUT_DIR/power_states.txt" 2>&1 || echo "N/A" > "$OUTPUT_DIR/power_states.txt"
cat /sys/power/disk > "$OUTPUT_DIR/power_disk.txt" 2>&1 || echo "N/A" > "$OUTPUT_DIR/power_disk.txt"
log_timestamp "Collected sleep configuration"

echo "[2/4] Enabling dynamic debug for ccp and amdtee..."

# Enable dynamic debug (with error handling)
if $SUDO test -d /sys/kernel/debug/dynamic_debug 2>/dev/null; then
    if $SUDO bash -c 'echo "module ccp +p" > /sys/kernel/debug/dynamic_debug/control' 2>&1; then
        log_timestamp "Enabled dynamic debug for ccp"
    else
        echo "Warning: Could not enable ccp dynamic debug" | tee -a "$OUTPUT_DIR/notes.txt"
    fi

    if $SUDO bash -c 'echo "module amdtee +p" > /sys/kernel/debug/dynamic_debug/control' 2>&1; then
        log_timestamp "Enabled dynamic debug for amdtee"
    else
        echo "Warning: Could not enable amdtee dynamic debug" | tee -a "$OUTPUT_DIR/notes.txt"
    fi

    # Save dynamic debug status
    $SUDO cat /sys/kernel/debug/dynamic_debug/control 2>/dev/null | grep -E '(ccp|amdtee)' > "$OUTPUT_DIR/dynamic_debug_status.txt" 2>&1 || true
else
    echo "Warning: debugfs not mounted or dynamic_debug not available" | tee -a "$OUTPUT_DIR/notes.txt"
fi

echo "[3/4] Ready to hibernate..."
echo ""
echo "=================================="
echo "Press Enter to hibernate now..."
echo "=================================="
read -r

log_timestamp "HIBERNATING NOW"
echo "Hibernating at: $(date '+%Y-%m-%d %H:%M:%S')"

$SUDO systemctl hibernate

# ===== SYSTEM WILL HIBERNATE HERE =====
# ===== Script continues after resume =====

sleep 1

log_timestamp "RESUMED FROM HIBERNATION"
echo ""
echo "=================================="
echo "System resumed at: $(date '+%Y-%m-%d %H:%M:%S')"
echo "=================================="
echo ""

# Give system a moment to stabilize
sleep 30
log_timestamp "Starting log collection (10 seconds after resume)"

echo "[4/4] Collecting post-resume logs..."

# Collect full dmesg (includes everything from boot through hibernate and resume)
if $SUDO dmesg > "$OUTPUT_DIR/dmesg-full.log" 2>&1; then
    log_timestamp "Collected full dmesg"
else
    echo "ERROR: Could not collect dmesg" | tee -a "$OUTPUT_DIR/notes.txt"
fi

# Collect filtered view of relevant messages
if $SUDO dmesg | grep -E '(ccp|psp|amd-pmf|amdtee|TEE|Hibernation)' > "$OUTPUT_DIR/dmesg-filtered.log" 2>&1; then
    log_timestamp "Collected filtered dmesg"
else
    echo "Note: No matching messages in dmesg filter" | tee -a "$OUTPUT_DIR/notes.txt"
fi

# Collect journalctl (current boot)
if $SUDO journalctl -b -k > "$OUTPUT_DIR/journalctl-full.log" 2>&1; then
    log_timestamp "Collected full journalctl"
else
    echo "ERROR: Could not collect journalctl" | tee -a "$OUTPUT_DIR/notes.txt"
fi

# Collect filtered journalctl
if $SUDO journalctl -b -k | grep -E '(ccp|psp|amd-pmf|amdtee|TEE|Hibernation)' > "$OUTPUT_DIR/journalctl-filtered.log" 2>&1; then
    log_timestamp "Collected filtered journalctl"
else
    echo "Note: No matching messages in journalctl filter" | tee -a "$OUTPUT_DIR/notes.txt"
fi

log_timestamp "Log collection complete"

# Analysis
echo "" | tee -a "$OUTPUT_DIR/analysis.txt"
echo "=== ANALYSIS ===" | tee -a "$OUTPUT_DIR/analysis.txt"
echo "" | tee -a "$OUTPUT_DIR/analysis.txt"

echo "1. Checking for 'psp enabled' message..." | tee -a "$OUTPUT_DIR/analysis.txt"
PSP_COUNT=$($SUDO dmesg | grep -c "psp enabled" || true)
echo "   Found $PSP_COUNT occurrence(s) of 'psp enabled'" | tee -a "$OUTPUT_DIR/analysis.txt"

if [ "$PSP_COUNT" -gt 0 ]; then
    $SUDO dmesg | grep -n "psp enabled" >> "$OUTPUT_DIR/analysis.txt"
fi
echo "" | tee -a "$OUTPUT_DIR/analysis.txt"

echo "2. Checking for PSP timeout error..." | tee -a "$OUTPUT_DIR/analysis.txt"
if $SUDO dmesg | grep -q "tee: command 0x5 timed out"; then
    echo "   FOUND: PSP timeout error present" | tee -a "$OUTPUT_DIR/analysis.txt"
    $SUDO dmesg | grep -n "tee: command 0x5 timed out" >> "$OUTPUT_DIR/analysis.txt"
else
    echo "   NOT FOUND: No PSP timeout errors" | tee -a "$OUTPUT_DIR/analysis.txt"
fi
echo "" | tee -a "$OUTPUT_DIR/analysis.txt"

echo "3. Checking for 'TEE enact cmd failed' errors..." | tee -a "$OUTPUT_DIR/analysis.txt"
TEE_COUNT=$($SUDO dmesg | grep -c "TEE enact cmd failed" || true)
echo "   Found $TEE_COUNT occurrence(s) of 'TEE enact cmd failed'" | tee -a "$OUTPUT_DIR/analysis.txt"

if [ "$TEE_COUNT" -gt 0 ]; then
    echo "   First 5 occurrences:" >> "$OUTPUT_DIR/analysis.txt"
    $SUDO dmesg | grep -n "TEE enact cmd failed" | head -5 >> "$OUTPUT_DIR/analysis.txt"
fi
echo "" | tee -a "$OUTPUT_DIR/analysis.txt"

echo "4. CCP/PSP device status..." | tee -a "$OUTPUT_DIR/analysis.txt"
$SUDO dmesg | grep "0000:c3:00.2" | tail -10 >> "$OUTPUT_DIR/analysis.txt" 2>&1 || echo "   No CCP device messages found" >> "$OUTPUT_DIR/analysis.txt"
echo "" | tee -a "$OUTPUT_DIR/analysis.txt"

log_timestamp "Analysis complete"

echo ""
echo "=================================="
echo "Debug Collection Complete!"
echo "=================================="
echo ""
echo "Output directory: $OUTPUT_DIR"
echo ""
echo "Key findings:"
cat "$OUTPUT_DIR/analysis.txt"
echo ""
echo "Timestamp log:"
cat "$TIMESTAMP_LOG"
echo ""
echo "To compress for email:"
echo "  cd ~ && tar -czf hibernate-debug.tar.gz $(basename "$OUTPUT_DIR")"
echo ""
