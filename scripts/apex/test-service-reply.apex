// Reads records and generates one draft.
// No record changes or email sending.

List<Case> testCases = [
    SELECT Id
    FROM Case
    WHERE CaseNumber = '00001038'
    WITH USER_MODE
    LIMIT 1
];

if (testCases.isEmpty()) {
    System.debug('HES_TEST: Case unavailable. No AI request made.');
} else {
    String draft = HESServiceReplyService.generateReply(
        testCases[0].Id,
        'Unknown. No verified coverage information is available.'
    );

    System.debug('HES_APEX_DRAFT: ' + draft);
}