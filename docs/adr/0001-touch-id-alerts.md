# Detect visible authentication prompts across applications

Parallel Git operations can use cached approvals, and other applications can request Touch ID too. A personal Mac should play Ping when a prompt appears and every 15 seconds while any remain visible, sharing one timer across applications. Keep approval policies unchanged and suppress reminders during login, screen lock and screen savers.

Try macOS window ownership metadata first, without collecting window titles or screen contents. The system UI can include password fallback dialogs and its identity may change with OS updates. Accept occasional password alerts, log only generic failures locally and verify both 1Password signing and SSH prompts before enabling a LaunchAgent. Accessibility requires separate consent.

On macOS 27.3 the system dialog appeared under a LocalAuthentication service. 1Password 8.12.50 presented its own 400 × 325 point window on layer 101. The detector allows some variation in height. A similar window may trigger a false alert, and layout changes can cause missed prompts without a detectable error.
