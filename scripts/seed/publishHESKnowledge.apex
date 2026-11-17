Knowledge__kav original = [
    SELECT IsVisibleInPkb, IsVisibleInCsp, IsVisibleInPrm
    FROM Knowledge__kav
    WHERE Id = 'ka0gK000001s633QAA'
    LIMIT 1
];

List<Knowledge__kav> drafts = [
    SELECT Id, KnowledgeArticleId, Title,
           IsVisibleInPkb, IsVisibleInCsp, IsVisibleInPrm
    FROM Knowledge__kav
    WHERE PublishStatus = 'Draft'
    AND Title IN (
        'Chiller - Alarm and Shutdown Response',
        'Chiller - Initial Troubleshooting Checklist',
        'Chiller - Low Cooling Performance',
        'Chiller - Preventive Maintenance Visit',
        'Compressor - High Discharge Temperature',
        'Compressor - Initial Troubleshooting Checklist',
        'Compressor - Preventive Maintenance Visit',
        'Equipment Coverage - Service Eligibility',
        'Technical Case - Preparing a Service Visit'
    )
];

System.debug('Draft articles found: ' + drafts.size());

if (drafts.size() != 9) {
    System.debug(LoggingLevel.ERROR,
        'Expected 9 drafts. Publication cancelled.');
} else {
    for (Knowledge__kav article : drafts) {
        article.IsVisibleInPkb = original.IsVisibleInPkb;
        article.IsVisibleInCsp = original.IsVisibleInCsp;
        article.IsVisibleInPrm = original.IsVisibleInPrm;
    }

    update drafts;

    for (Knowledge__kav article : drafts) {
        KbManagement.PublishingService.publishArticle(
            article.KnowledgeArticleId,
            true
        );

        System.debug('Published: ' + article.Title);
    }
}