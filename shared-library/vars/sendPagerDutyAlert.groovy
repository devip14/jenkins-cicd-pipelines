/**
 * Shared pipeline step: sends a PagerDuty alert via Events API v2.
 * Usage:
 *   sendPagerDutyAlert(
 *     summary:    "EMR cluster unhealthy in prod",
 *     severity:   "critical",   // critical | error | warning | info
 *     routingKey: env.PAGERDUTY_KEY,
 *     dedupKey:   "emr-prod-unhealthy-${BUILD_NUMBER}"  // optional
 *   )
 */
def call(Map args) {
    def summary    = args.get('summary',    'Jenkins pipeline alert')
    def severity   = args.get('severity',   'error')
    def routingKey = args.get('routingKey', '')
    def dedupKey   = args.get('dedupKey',  "jenkins-${env.JOB_NAME}-${env.BUILD_NUMBER}")
    def action     = args.get('action',     'trigger')  // trigger | acknowledge | resolve

    if (!routingKey) {
        echo "PAGERDUTY_KEY not configured — skipping PagerDuty alert"
        return
    }

    def payload = """
    {
      "routing_key": "${routingKey}",
      "event_action": "${action}",
      "dedup_key": "${dedupKey}",
      "payload": {
        "summary":   "${summary}",
        "severity":  "${severity}",
        "source":    "Jenkins",
        "component": "${env.JOB_NAME}",
        "custom_details": {
          "build_number": "${env.BUILD_NUMBER}",
          "build_url":    "${env.BUILD_URL}",
          "branch":       "${env.GIT_BRANCH ?: 'unknown'}"
        }
      }
    }
    """

    try {
        def response = httpRequest(
            url:             'https://events.pagerduty.com/v2/enqueue',
            httpMode:        'POST',
            contentType:     'APPLICATION_JSON',
            requestBody:     payload,
            validResponseCodes: '200:202',
            quiet:           true
        )
        echo "PagerDuty alert sent (${action}): ${dedupKey}"
    } catch (Exception e) {
        echo "PagerDuty alert failed (non-blocking): ${e.message}"
    }
}
