import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { refreshApex } from '@salesforce/apex';
import getCreditLineHealth from '@salesforce/apex/CLA_CreditLineHealthController.getCreditLineHealth';
import LOCALE from '@salesforce/i18n/locale';

const HEALTH_DISPLAY = {
    critical: { label: 'Critical', badgeClass: 'slds-badge slds-theme_error', barClass: 'bar-fill bar-critical', rowClass: 'line line-critical' },
    warning: { label: 'Warning', badgeClass: 'slds-badge slds-theme_warning', barClass: 'bar-fill bar-warning', rowClass: 'line line-warning' },
    ok: { label: 'Healthy', badgeClass: 'slds-badge slds-theme_success', barClass: 'bar-fill bar-ok', rowClass: 'line' },
    inactive: { label: '', badgeClass: 'slds-badge', barClass: 'bar-fill bar-inactive', rowClass: 'line line-inactive' }
};

const barWidth = (percent) => {
    const value = Number(percent) || 0;
    return `width: ${Math.min(Math.max(value, 0), 100)}%`;
};

// Phrases are built here, not in the template: the LWC compiler drops the spaces
// between text and child components such as lightning-formatted-number.
const numberFormat = new Intl.NumberFormat(LOCALE, { maximumFractionDigits: 0 });
const dateFormat = new Intl.DateTimeFormat(LOCALE, { day: '2-digit', month: 'short', year: 'numeric', timeZone: 'UTC' });
const formatAmount = (value) => numberFormat.format(Number(value) || 0);
const formatDate = (value) => (value ? dateFormat.format(new Date(value)) : '');

const formatPercent = (percent) => (percent === null || percent === undefined ? '—' : `${percent}%`);

export default class ClaCreditLineHealth extends NavigationMixin(LightningElement) {
    @api recordId;
    @api cardTitle = 'Credit Line Health';
    @api warningPercent = 80;
    @api criticalPercent = 90;
    @api expiryWarningDays = 60;
    @api includeExpired = false;

    summary;
    error;
    isLoading = true;
    wiredResult;

    @wire(getCreditLineHealth, {
        accountId: '$recordId',
        warningPercent: '$warningPercent',
        criticalPercent: '$criticalPercent',
        expiryWarningDays: '$expiryWarningDays',
        includeExpired: '$includeExpired'
    })
    wiredHealth(result) {
        this.wiredResult = result;
        const { data, error } = result;
        if (data) {
            this.summary = data;
            this.error = undefined;
            this.isLoading = false;
        } else if (error) {
            this.summary = undefined;
            this.error = this.reduceError(error);
            this.isLoading = false;
        }
    }

    get hasLines() {
        return !!this.summary && this.summary.lines.length > 0;
    }

    get isEmpty() {
        return !this.isLoading && !this.error && !this.hasLines;
    }

    get lines() {
        if (!this.summary) {
            return [];
        }
        return this.summary.lines.map((line) => {
            const display = HEALTH_DISPLAY[line.healthLevel] || HEALTH_DISPLAY.inactive;
            const isInactive = line.healthLevel === 'inactive';
            return {
                ...line,
                healthLabel: isInactive ? line.status : display.label,
                badgeClass: display.badgeClass,
                barClass: display.barClass,
                rowClass: display.rowClass,
                barStyle: barWidth(line.utilisationPercent),
                percentLabel: formatPercent(line.utilisationPercent),
                isOverLimit: line.utilisationPercent > 100,
                showExpiry: line.expiryDate !== null && line.expiryDate !== undefined,
                usageText: `${formatAmount(line.drawnAmount)} of ${formatAmount(line.approvedLimit)} ${line.currencyCode || ''} used`,
                availableText: `${formatAmount(line.remainingAmount)} available`,
                expiryText: [formatDate(line.expiryDate), this.expiryLabel(line)].filter(Boolean).join(' · '),
                expiryClass: line.expiringSoon ? 'expiry expiry-soon' : 'expiry',
                roleLabel: line.isPrimaryCustomer ? 'Primary customer' : 'Linked customer',
                subtitle: [line.identificationNumber, line.type, line.country].filter(Boolean).join(' · '),
                ariaLabel: `${line.name}: ${formatPercent(line.utilisationPercent)} used`
            };
        });
    }

    get totals() {
        if (!this.summary) {
            return [];
        }
        return this.summary.totals.map((total) => ({
            ...total,
            key: total.currencyCode || 'none',
            percentLabel: formatPercent(total.utilisationPercent),
            approvedText: formatAmount(total.approvedLimit),
            drawnText: formatAmount(total.drawnAmount),
            remainingText: formatAmount(total.remainingAmount),
            linesLabel: total.lineCount === 1 ? '1 approved line' : `${total.lineCount} approved lines`
        }));
    }

    get hasTotals() {
        return this.totals.length > 0;
    }

    get alerts() {
        if (!this.summary) {
            return [];
        }
        const { criticalCount, warningCount, expiringSoonCount } = this.summary;
        const result = [];
        if (criticalCount > 0) {
            result.push({ key: 'critical', className: 'alert alert-critical', icon: 'utility:error', variant: 'error',
                text: `${criticalCount} ${criticalCount === 1 ? 'line is' : 'lines are'} at or above ${this.summary.criticalPercent}% used` });
        }
        if (warningCount > 0) {
            result.push({ key: 'warning', className: 'alert alert-warning', icon: 'utility:warning', variant: 'warning',
                text: `${warningCount} ${warningCount === 1 ? 'line is' : 'lines are'} at or above ${this.summary.warningPercent}% used` });
        }
        if (expiringSoonCount > 0) {
            result.push({ key: 'expiry', className: 'alert alert-info', icon: 'utility:clock', variant: null,
                text: `${expiringSoonCount} ${expiringSoonCount === 1 ? 'line expires' : 'lines expire'} within ${this.summary.expiryWarningDays} days` });
        }
        return result;
    }

    get hasAlerts() {
        return this.alerts.length > 0;
    }

    expiryLabel(line) {
        if (line.daysToExpiry === null || line.daysToExpiry === undefined) {
            return '';
        }
        if (line.daysToExpiry < 0) {
            return 'Expired';
        }
        if (line.daysToExpiry === 0) {
            return 'Expires today';
        }
        return line.daysToExpiry === 1 ? 'Expires in 1 day' : `Expires in ${line.daysToExpiry} days`;
    }

    handleOpenLine(event) {
        event.preventDefault();
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: {
                recordId: event.currentTarget.dataset.id,
                objectApiName: 'CLA_Credit_Line__c',
                actionName: 'view'
            }
        });
    }

    handleRefresh() {
        this.isLoading = true;
        refreshApex(this.wiredResult).finally(() => {
            this.isLoading = false;
        });
    }

    reduceError(error) {
        if (Array.isArray(error?.body)) {
            return error.body.map((e) => e.message).join(', ');
        }
        return error?.body?.message || error?.message || 'Credit line data could not be loaded.';
    }
}
