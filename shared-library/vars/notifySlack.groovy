/**
 * Shared pipeline step: sends a Slack notification via webhook.
 * Usage: notifySlack(message: "Deploy complete", color: "good", webhookUrl: env.SLACK_WEBHOOK)
 */
def call(Map args) {
    def color      = args.get('color', '#439FE0')
    def message    = args.get('message', 'Pipeline notification')
    def webhookUrl = args.get('webhookUrl', '')

    if (!webhookUrl) {
        echo "SLACK_WEBHOOK not configured — skipping notification"
        return
    }

    def colorMap = [good: '#36a64f', danger: '#e01e5a', warning: '#ECB22E']
    def hexColor = colorMap.get(color, color)

    def payload = """
    {
      "attachments": [{
        "color": "${hexColor}",
        "text": "${message}",
        "footer": "Jenkins | ${env.JOB_NAME} #${env.BUILD_NUMBER}",
        "ts": ${System.currentTimeMillis() / 1000L}
      }]
    }
    """

    try {
        httpRequest(
            url:         webhookUrl,
            httpMode:    'POST',
            contentType: 'APPLICATION_JSON',
            requestBody: payload,
            validResponseCodes: '200'
        )
    } catch (Exception e) {
        echo "Slack notification failed (non-blocking): ${e.message}"
    }
}
