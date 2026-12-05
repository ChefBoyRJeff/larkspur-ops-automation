# PSScriptAnalyzer settings for runbooks/ and scripts/ (M6). All default rules run; errors and warnings fail the
# checks. Information-level notes (for example positional parameters) are not reported.
# tests/ is not analyzed: its stand-in Az functions are deliberately global and their parameters unused.
@{
    Severity = @('Error', 'Warning')
}
