# Final Practice -- Notes

## Task 5: the monitoring signal

Had the Route 53 `HealthCheckStatus` alarm on `/healthz` at NodePort 30080 existed before Task 2, it would have gone to ALARM within about three minutes of the broken rollout, because no Pod ever passed its readiness probe (template label `app: web` did not match the selector, and the container port was 8080 instead of 8000), so the Service had no endpoints and every check failed even though the pipeline reported green. I chose `Minimum < 1` for 2 of 3 one-minute periods (matching Route 53's one-minute publishing interval), with missing data treated as breaching, because a single failing checker region should not page anyone but two consecutive minutes of failed checks means users really cannot reach the app.
