# Helper to generate trade input and check outputs
# Usage: Get-TradeInput <code>

function Get-TradeInput {
    param([string]$code)
    $sql = "select core.trade_written_input('$code')"
    # Will use execute_sql
}
