/*
* -----------------------------------------------------------------------------------------
* Apex Class Name     CLA_CreditLineHealthController
* @Created Date       12-03-2026
* @Used By            claCreditLineHealth (LWC on the Account record page)
* @Test Covered By    CLA_CreditLineHealthController_Test
* @SystemLayer        Controller
* ------------------------------------------------------------------------------------------
* @description        Returns the credit lines of an Account with their utilisation and a
*                     health level (ok / warning / critical / inactive), plus totals per
*                     currency. An Account's credit lines are those where it is the primary
*                     customer (CLA_Credit_Line__c.CLA_Account__c) or a credit line customer
*                     (CLA_Credit_Line_Account__c.CLA_Account__c).
*                     Amounts are never summed across currencies: each credit line has its
*                     own CLA_Currency__c.
* ------------------------------------------------------------------------------------------
*/
public with sharing class CLA_CreditLineHealthController {

    @TestVisible private static final String HEALTH_OK = 'ok';
    @TestVisible private static final String HEALTH_WARNING = 'warning';
    @TestVisible private static final String HEALTH_CRITICAL = 'critical';
    @TestVisible private static final String HEALTH_INACTIVE = 'inactive';

    private static final String STATUS_APPROVED = 'Approved';
    private static final String STATUS_EXPIRED = 'Expired';
    private static final String STATUS_DELETED = 'Deleted';

    private static final Decimal DEFAULT_WARNING_PERCENT = 80;
    private static final Decimal DEFAULT_CRITICAL_PERCENT = 90;
    private static final Integer DEFAULT_EXPIRY_WARNING_DAYS = 60;

/*
* ------------------------------------------------------------------------------------------------------
* @Method Name     getCreditLineHealth
* @description     Returns the credit line health summary for an Account.
* ------------------------------------------------------------------------------------------------------
* @param       accountId           Account record Id
* @param       warningPercent      Utilisation % at which a line is flagged as warning (default 80)
* @param       criticalPercent     Utilisation % at which a line is flagged as critical (default 90)
* @param       expiryWarningDays   Lines expiring within this many days are flagged (default 60)
* @param       includeExpired      Whether Expired lines are returned
* @return      HealthSummary
* ------------------------------------------------------------------------------------------------------
*/
    @AuraEnabled(cacheable=true)
    public static HealthSummary getCreditLineHealth(Id accountId, Decimal warningPercent,
            Decimal criticalPercent, Integer expiryWarningDays, Boolean includeExpired) {

        if (accountId == null) {
            throw new AuraHandledException('An Account Id is required.');
        }

        Settings oSettings = new Settings(warningPercent, criticalPercent, expiryWarningDays);

        List<String> listExcludedStatuses = new List<String>{ STATUS_DELETED };
        if (includeExpired != true) {
            listExcludedStatuses.add(STATUS_EXPIRED);
        }

        try {
            Set<Id> setCreditLineIds = new Set<Id>();
            for (CLA_Credit_Line_Account__c oCustomer : [SELECT CLA_Credit_Line__c
                                                         FROM CLA_Credit_Line_Account__c
                                                         WHERE CLA_Account__c = :accountId
                                                         WITH USER_MODE
                                                         LIMIT 2000]) {
                setCreditLineIds.add(oCustomer.CLA_Credit_Line__c);
            }

            List<CLA_Credit_Line__c> listCreditLines = [
                SELECT Id, Name, CLA_Account__c, CLA_Credit_Line_identification_number__c,
                       CLA_Status__c, CLA_Type__c, CLA_Currency__c, CLA_Country__c,
                       CLA_Approved_Limit__c, CLA_Total_Drawn_Amount__c, CLA_Remaining_Amount__c,
                       CLA_Max_Allowed_Group_Exposure__c, CLA_Expiry_Date__c,
                       CLA_Credit_Line_Consumption_Count__c
                FROM CLA_Credit_Line__c
                WHERE (CLA_Account__c = :accountId OR Id IN :setCreditLineIds)
                AND CLA_Status__c NOT IN :listExcludedStatuses
                WITH USER_MODE
                ORDER BY CLA_Expiry_Date__c ASC NULLS LAST
                LIMIT 200
            ];

            return buildSummary(accountId, listCreditLines, oSettings, Date.today());
        } catch (Exception e) {
            AuraHandledException oException = new AuraHandledException(e.getMessage());
            oException.setMessage(e.getMessage());
            throw oException;
        }
    }

/*
* ------------------------------------------------------------------------------------------------------
* @Method Name     buildSummary
* @description     Turns credit line records into the health summary. No queries, so it can be
*                  tested with in-memory records.
* ------------------------------------------------------------------------------------------------------
*/
    @TestVisible
    private static HealthSummary buildSummary(Id accountId, List<CLA_Credit_Line__c> listCreditLines,
            Settings oSettings, Date dToday) {

        HealthSummary oSummary = new HealthSummary();
        oSummary.warningPercent = oSettings.warningPercent;
        oSummary.criticalPercent = oSettings.criticalPercent;
        oSummary.expiryWarningDays = oSettings.expiryWarningDays;

        Map<String, CurrencyTotal> mapTotals = new Map<String, CurrencyTotal>();

        for (CLA_Credit_Line__c oCreditLine : listCreditLines) {
            CreditLineHealth oHealth = toHealth(accountId, oCreditLine, oSettings, dToday);
            oSummary.lines.add(oHealth);

            if (oHealth.healthLevel == HEALTH_CRITICAL) {
                oSummary.criticalCount++;
            } else if (oHealth.healthLevel == HEALTH_WARNING) {
                oSummary.warningCount++;
            }
            if (oHealth.expiringSoon) {
                oSummary.expiringSoonCount++;
            }

            // Totals only count Approved lines: that is the credit actually available.
            if (oHealth.status == STATUS_APPROVED) {
                String sCurrency = String.isBlank(oHealth.currencyCode) ? '' : oHealth.currencyCode;
                CurrencyTotal oTotal = mapTotals.get(sCurrency);
                if (oTotal == null) {
                    oTotal = new CurrencyTotal(sCurrency);
                    mapTotals.put(sCurrency, oTotal);
                }
                oTotal.add(oHealth);
            }
        }

        oSummary.lines.sort();
        for (CurrencyTotal oTotal : mapTotals.values()) {
            oTotal.calculateUtilisation();
            oSummary.totals.add(oTotal);
        }
        return oSummary;
    }

/*
* ------------------------------------------------------------------------------------------------------
* @Method Name     toHealth
* @description     Calculates utilisation, health level and expiry flags for one credit line.
* ------------------------------------------------------------------------------------------------------
*/
    @TestVisible
    private static CreditLineHealth toHealth(Id accountId, CLA_Credit_Line__c oCreditLine,
            Settings oSettings, Date dToday) {

        CreditLineHealth oHealth = new CreditLineHealth();
        oHealth.id = oCreditLine.Id;
        oHealth.name = oCreditLine.Name;
        oHealth.identificationNumber = oCreditLine.CLA_Credit_Line_identification_number__c;
        oHealth.status = oCreditLine.CLA_Status__c;
        oHealth.type = oCreditLine.CLA_Type__c;
        oHealth.currencyCode = oCreditLine.CLA_Currency__c;
        oHealth.country = oCreditLine.CLA_Country__c;
        oHealth.isPrimaryCustomer = accountId != null && oCreditLine.CLA_Account__c == accountId;
        oHealth.approvedLimit = nullToZero(oCreditLine.CLA_Approved_Limit__c);
        oHealth.drawnAmount = nullToZero(oCreditLine.CLA_Total_Drawn_Amount__c);
        oHealth.remainingAmount = oCreditLine.CLA_Remaining_Amount__c != null
            ? oCreditLine.CLA_Remaining_Amount__c
            : oHealth.approvedLimit - oHealth.drawnAmount;
        oHealth.maxGroupExposure = oCreditLine.CLA_Max_Allowed_Group_Exposure__c;
        oHealth.consumptionCount = oCreditLine.CLA_Credit_Line_Consumption_Count__c == null
            ? 0 : Integer.valueOf(oCreditLine.CLA_Credit_Line_Consumption_Count__c);
        oHealth.expiryDate = oCreditLine.CLA_Expiry_Date__c;

        oHealth.utilisationPercent = utilisation(oHealth.drawnAmount, oHealth.approvedLimit);

        if (oHealth.expiryDate != null) {
            oHealth.daysToExpiry = dToday.daysBetween(oHealth.expiryDate);
            oHealth.expiringSoon = oHealth.status == STATUS_APPROVED
                && oHealth.daysToExpiry >= 0
                && oHealth.daysToExpiry <= oSettings.expiryWarningDays;
        }

        if (oHealth.status != STATUS_APPROVED) {
            oHealth.healthLevel = HEALTH_INACTIVE;
        } else if (oHealth.utilisationPercent != null && oHealth.utilisationPercent >= oSettings.criticalPercent) {
            oHealth.healthLevel = HEALTH_CRITICAL;
        } else if (oHealth.utilisationPercent != null && oHealth.utilisationPercent >= oSettings.warningPercent) {
            oHealth.healthLevel = HEALTH_WARNING;
        } else {
            oHealth.healthLevel = HEALTH_OK;
        }
        return oHealth;
    }

    @TestVisible
    private static Decimal utilisation(Decimal dDrawn, Decimal dLimit) {
        if (dLimit == null || dLimit <= 0) {
            return dDrawn != null && dDrawn > 0 ? 100 : null;
        }
        return (nullToZero(dDrawn) * 100 / dLimit).setScale(1, RoundingMode.HALF_UP);
    }

    private static Decimal nullToZero(Decimal dValue) {
        return dValue == null ? 0 : dValue;
    }

/*
* ------------------------------------------------------------------------------------------------------
* Inner classes
* ------------------------------------------------------------------------------------------------------
*/
    @TestVisible
    private class Settings {
        public Decimal warningPercent;
        public Decimal criticalPercent;
        public Integer expiryWarningDays;

        public Settings(Decimal dWarning, Decimal dCritical, Integer iExpiryDays) {
            warningPercent = (dWarning == null || dWarning <= 0) ? DEFAULT_WARNING_PERCENT : dWarning;
            criticalPercent = (dCritical == null || dCritical <= 0) ? DEFAULT_CRITICAL_PERCENT : dCritical;
            if (criticalPercent < warningPercent) {
                Decimal dSwap = warningPercent;
                warningPercent = criticalPercent;
                criticalPercent = dSwap;
            }
            expiryWarningDays = (iExpiryDays == null || iExpiryDays < 0) ? DEFAULT_EXPIRY_WARNING_DAYS : iExpiryDays;
        }
    }

    public class HealthSummary {
        @AuraEnabled public List<CreditLineHealth> lines = new List<CreditLineHealth>();
        @AuraEnabled public List<CurrencyTotal> totals = new List<CurrencyTotal>();
        @AuraEnabled public Integer criticalCount = 0;
        @AuraEnabled public Integer warningCount = 0;
        @AuraEnabled public Integer expiringSoonCount = 0;
        @AuraEnabled public Decimal warningPercent;
        @AuraEnabled public Decimal criticalPercent;
        @AuraEnabled public Integer expiryWarningDays;
    }

    public class CreditLineHealth implements Comparable {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String identificationNumber;
        @AuraEnabled public String status;
        @AuraEnabled public String type;
        @AuraEnabled public String currencyCode;
        @AuraEnabled public String country;
        @AuraEnabled public Boolean isPrimaryCustomer = false;
        @AuraEnabled public Decimal approvedLimit;
        @AuraEnabled public Decimal drawnAmount;
        @AuraEnabled public Decimal remainingAmount;
        @AuraEnabled public Decimal maxGroupExposure;
        @AuraEnabled public Decimal utilisationPercent;
        @AuraEnabled public Integer consumptionCount;
        @AuraEnabled public Date expiryDate;
        @AuraEnabled public Integer daysToExpiry;
        @AuraEnabled public Boolean expiringSoon = false;
        @AuraEnabled public String healthLevel;

        // Most urgent first: critical, warning, ok, inactive; then highest utilisation.
        public Integer compareTo(Object oOther) {
            CreditLineHealth oThat = (CreditLineHealth) oOther;
            Integer iRank = rank(healthLevel) - rank(oThat.healthLevel);
            if (iRank != 0) {
                return iRank;
            }
            Decimal dThis = utilisationPercent == null ? -1 : utilisationPercent;
            Decimal dThat = oThat.utilisationPercent == null ? -1 : oThat.utilisationPercent;
            return dThis == dThat ? 0 : (dThis > dThat ? -1 : 1);
        }

        private Integer rank(String sLevel) {
            if (sLevel == HEALTH_CRITICAL) { return 0; }
            if (sLevel == HEALTH_WARNING) { return 1; }
            if (sLevel == HEALTH_OK) { return 2; }
            return 3;
        }
    }

    public class CurrencyTotal {
        @AuraEnabled public String currencyCode;
        @AuraEnabled public Decimal approvedLimit = 0;
        @AuraEnabled public Decimal drawnAmount = 0;
        @AuraEnabled public Decimal remainingAmount = 0;
        @AuraEnabled public Decimal utilisationPercent;
        @AuraEnabled public Integer lineCount = 0;

        public CurrencyTotal(String sCurrency) {
            currencyCode = sCurrency;
        }

        public void add(CreditLineHealth oHealth) {
            approvedLimit += oHealth.approvedLimit;
            drawnAmount += oHealth.drawnAmount;
            remainingAmount += oHealth.remainingAmount;
            lineCount++;
        }

        public void calculateUtilisation() {
            utilisationPercent = utilisation(drawnAmount, approvedLimit);
        }
    }
}
