package dev.commy.app.tunnel

/** What to do when the activity starts with no service in this process. */
internal enum class TunnelRecovery {
    NONE,
    CLEAR,
    REPORT_LOSS,
    ;

    companion object {
        /**
         * Android may remove the foreground notification with the process.
         * A durable start on this boot, without a corresponding stop, also
         * proves an interruption. A missing boot number proves nothing.
         */
        fun plan(
            tunnelUp: Boolean,
            lockdown: Boolean,
            orphaned: Boolean,
            tunnelBoot: Int,
            currentBoot: Int,
        ): TunnelRecovery {
            val sameBoot = tunnelBoot >= 0 && tunnelBoot == currentBoot
            return when {
                tunnelUp && (orphaned || sameBoot) -> REPORT_LOSS
                orphaned || lockdown -> CLEAR
                else -> NONE
            }
        }
    }
}
