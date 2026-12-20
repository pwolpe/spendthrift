import Foundation

// MARK: - Compensation & Tax Profile (optional, saved in Library)

/// Filing status for the built-in U.S. tax bracket estimator.
enum FilingStatus: String, Codable, CaseIterable, Identifiable, Hashable {
    case single = "Single"
    case marriedJoint = "Married Filing Jointly"
    case headOfHousehold = "Head of Household"

    var id: String { rawValue }
    var shortLabel: String {
        switch self {
        case .single: "Single"
        case .marriedJoint: "Married Joint"
        case .headOfHousehold: "Head of Household"
        }
    }
}

/// Tax jurisdiction for deterministic Federal + FICA + State/Local calculations.
enum TaxJurisdiction: String, Codable, CaseIterable, Identifiable, Hashable {
    case nyc = "NYC (Fed + NY + NYC)"
    case nyState = "New York State (Fed + NY)"
    case california = "California (Fed + CA)"
    case noStateTax = "No State Income Tax (Fed only)"
    case custom = "Other State (Custom Rate)"

    var id: String { rawValue }
    var shortLabel: String {
        switch self {
        case .nyc: "NYC"
        case .nyState: "NY State"
        case .california: "CA"
        case .noStateTax: "Fed only"
        case .custom: "Custom"
        }
    }
}

/// Annual gross compensation inputs for a year (or current run-rate).
struct CompYear: Codable, Hashable {
    /// Annual gross base salary.
    var baseSalary: Double = 0
    /// Annual gross cash bonus (e.g., December year-end bonus).
    var cashBonus: Double = 0
    /// Annual RSU / equity vests (either net-settled value deposited to brokerage, or gross vest value).
    var rsuVests: Double = 0
    /// When true, `rsuVests` is already after tax withholding (net-settled shares hitting brokerage).
    var rsuIsNetSettled: Bool = true
    /// Optional annual gross dividend equivalents on unvested RSUs (paid through payroll).
    var rsuDividends: Double = 0
    /// Annual pre-tax payroll deductions (401(k), HSA, pre-tax medical) reducing taxable income.
    var preTaxDeductions: Double = 0

    var grossCashComp: Double { max(0, baseSalary) + max(0, cashBonus) }
    var hasAnyComp: Bool { grossCashComp > 0.5 || rsuVests > 0.5 || rsuDividends > 0.5 }
    var hasEquity: Bool { rsuVests > 0.5 || rsuDividends > 0.5 }

    init(baseSalary: Double = 0, cashBonus: Double = 0, rsuVests: Double = 0,
         rsuIsNetSettled: Bool = true, rsuDividends: Double = 0, preTaxDeductions: Double = 0) {
        self.baseSalary = baseSalary
        self.cashBonus = cashBonus
        self.rsuVests = rsuVests
        self.rsuIsNetSettled = rsuIsNetSettled
        self.rsuDividends = rsuDividends
        self.preTaxDeductions = preTaxDeductions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseSalary = (try? c.decodeIfPresent(Double.self, forKey: .baseSalary)) ?? 0
        cashBonus = (try? c.decodeIfPresent(Double.self, forKey: .cashBonus)) ?? 0
        rsuVests = (try? c.decodeIfPresent(Double.self, forKey: .rsuVests)) ?? 0
        rsuIsNetSettled = (try? c.decodeIfPresent(Bool.self, forKey: .rsuIsNetSettled)) ?? true
        rsuDividends = (try? c.decodeIfPresent(Double.self, forKey: .rsuDividends)) ?? 0
        preTaxDeductions = (try? c.decodeIfPresent(Double.self, forKey: .preTaxDeductions)) ?? 0
    }
}

/// Optional compensation, tax, and retirement-lens settings saved in `Library`.
/// Completely optional: regular earners who never set this up see measured bank pay with zero clutter.
struct CompProfile: Codable, Hashable {
    var filingStatus: FilingStatus = .marriedJoint
    var jurisdiction: TaxJurisdiction = .nyc
    /// Used only when `jurisdiction == .custom` (e.g. 0.05 for 5% effective state+local rate).
    var customStateRate: Double = 0.05
    /// Optional flat effective tax rate override on cash comp (e.g. 0.43 for 43%) from a CPA or return.
    var effectiveRateOverride: Double? = nil
    /// Optional itemized deductions (mortgage interest + SALT + charity). When above the standard deduction, used for Federal tax.
    var itemizedDeductions: Double = 0
    /// When true for Married Filing Jointly, Social Security wage cap is modeled across two earners.
    var dualEarner: Bool = false
    /// Default / current run-rate annual compensation (used for Last 12 Months and any year without an override).
    var current: CompYear = CompYear()
    /// Optional per-calendar-year overrides keyed by year string (e.g. "2025", "2026").
    var byYear: [String: CompYear]? = nil
    /// Assumed blended effective tax rate on investment payouts (dividends / partnership distributions) for cash-to-invest reconciliation.
    var investmentTaxRate: Double = 0.30
    /// Assumed blended effective tax rate in retirement (for translating ex-tax spend into pre-tax portfolio income needed).
    var retirementTaxRate: Double = 0.25
    /// Safe withdrawal rate for the retirement portfolio translator (e.g. 0.04 = 4%).
    var withdrawalRate: Double = 0.04
    /// When true and cash comp is configured, the Overview hero can default to Cash Comp framing.
    var useForOverview: Bool = true

    var isConfigured: Bool { current.hasAnyComp || (byYear?.values.contains(where: \.hasAnyComp) ?? false) }

    /// Compensation applicable to a given calendar year (falls back to `current` when no year-specific entry exists).
    func comp(forYear year: Int?) -> (comp: CompYear, isYearSpecific: Bool) {
        if let year, let specific = byYear?[String(year)], specific.hasAnyComp {
            return (specific, true)
        }
        return (current, false)
    }

    init(filingStatus: FilingStatus = .marriedJoint,
         jurisdiction: TaxJurisdiction = .nyc,
         customStateRate: Double = 0.05,
         effectiveRateOverride: Double? = nil,
         itemizedDeductions: Double = 0,
         dualEarner: Bool = false,
         current: CompYear = CompYear(),
         byYear: [String: CompYear]? = nil,
         investmentTaxRate: Double = 0.30,
         retirementTaxRate: Double = 0.25,
         withdrawalRate: Double = 0.04,
         useForOverview: Bool = true) {
        self.filingStatus = filingStatus
        self.jurisdiction = jurisdiction
        self.customStateRate = customStateRate
        self.effectiveRateOverride = effectiveRateOverride
        self.itemizedDeductions = itemizedDeductions
        self.dualEarner = dualEarner
        self.current = current
        self.byYear = byYear
        self.investmentTaxRate = investmentTaxRate
        self.retirementTaxRate = retirementTaxRate
        self.withdrawalRate = withdrawalRate
        self.useForOverview = useForOverview
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filingStatus = (try? c.decodeIfPresent(FilingStatus.self, forKey: .filingStatus)) ?? .marriedJoint
        jurisdiction = (try? c.decodeIfPresent(TaxJurisdiction.self, forKey: .jurisdiction)) ?? .nyc
        customStateRate = (try? c.decodeIfPresent(Double.self, forKey: .customStateRate)) ?? 0.05
        effectiveRateOverride = try? c.decodeIfPresent(Double.self, forKey: .effectiveRateOverride)
        itemizedDeductions = (try? c.decodeIfPresent(Double.self, forKey: .itemizedDeductions)) ?? 0
        dualEarner = (try? c.decodeIfPresent(Bool.self, forKey: .dualEarner)) ?? false
        current = (try? c.decodeIfPresent(CompYear.self, forKey: .current)) ?? CompYear()
        byYear = try? c.decodeIfPresent([String: CompYear].self, forKey: .byYear)
        investmentTaxRate = (try? c.decodeIfPresent(Double.self, forKey: .investmentTaxRate)) ?? 0.30
        retirementTaxRate = (try? c.decodeIfPresent(Double.self, forKey: .retirementTaxRate)) ?? 0.25
        withdrawalRate = (try? c.decodeIfPresent(Double.self, forKey: .withdrawalRate)) ?? 0.04
        useForOverview = (try? c.decodeIfPresent(Bool.self, forKey: .useForOverview)) ?? true
    }
}

// MARK: - Deterministic Pure-Swift Tax Engine

/// Pure-Swift U.S. tax calculator (Federal + FICA + NY/NYC/CA/Custom).
/// Every figure is computed deterministically in code using 2025/2026 brackets and standard deductions.
enum TaxEngine {
    struct Breakdown: Equatable {
        let gross: Double
        let preTaxDeductions: Double
        let federal: Double
        let fica: Double
        let state: Double
        let local: Double
        let usedOverride: Bool

        var totalTax: Double { federal + fica + state + local }
        var afterTax: Double { max(0, gross - preTaxDeductions - totalTax) }
        /// Cash take-home including pre-tax retirement savings is separate; this is spendable after-tax cash.
        var effectiveRate: Double { gross > 0.5 ? totalTax / gross : 0 }
    }

    private struct Bracket {
        let upTo: Double
        let rate: Double
    }

    /// Computes full annual tax breakdown on W-2 / ordinary earned income.
    static func estimate(gross: Double, preTaxDeductions: Double = 0,
                         status: FilingStatus, jurisdiction: TaxJurisdiction,
                         customStateRate: Double = 0.05,
                         effectiveRateOverride: Double? = nil,
                         itemizedDeductions: Double = 0,
                         dualEarner: Bool = false,
                         taxYear: Int = 2026) -> Breakdown {
        let cleanGross = max(0, gross)
        guard cleanGross > 0.5 else {
            return Breakdown(gross: 0, preTaxDeductions: 0, federal: 0, fica: 0, state: 0, local: 0, usedOverride: false)
        }
        let deductions = min(max(0, preTaxDeductions), cleanGross)
        let agi = max(0, cleanGross - deductions)

        if let override = effectiveRateOverride {
            let clamped = min(max(override, 0), 0.75)
            return Breakdown(gross: cleanGross, preTaxDeductions: deductions,
                             federal: cleanGross * clamped, fica: 0, state: 0, local: 0, usedOverride: true)
        }

        // Federal ordinary income tax (2025/2026 indexed brackets + greater of standard or itemized deduction).
        let fedDeduction = max(federalStandardDeduction(status, taxYear: taxYear), max(0, itemizedDeductions))
        let fedTaxable = max(0, agi - fedDeduction)
        let federal = progressive(fedTaxable, brackets: federalBrackets(status, taxYear: taxYear))

        // FICA applies to gross wages (pre-tax 401(k) does not exempt FICA; Social Security caps per earner).
        let fica = calculateFICA(wages: cleanGross, status: status, dualEarner: dualEarner, taxYear: taxYear)

        // State & local taxes.
        let state: Double
        let local: Double
        switch jurisdiction {
        case .noStateTax:
            state = 0
            local = 0
        case .nyState:
            let nyTaxable = max(0, agi - nyStandardDeduction(status))
            state = calculateNYState(taxable: nyTaxable, agi: agi, status: status)
            local = 0
        case .nyc:
            let nyTaxable = max(0, agi - nyStandardDeduction(status))
            state = calculateNYState(taxable: nyTaxable, agi: agi, status: status)
            local = progressive(nyTaxable, brackets: nycBrackets(status))
        case .california:
            let caTaxable = max(0, agi - caStandardDeduction(status))
            // CA income tax + 1% Mental Health Services Tax over $1M + ~1.2% CA SDI.
            let baseCA = progressive(caTaxable, brackets: caBrackets(status))
            let mhsa = max(0, caTaxable - 1_000_000) * 0.01
            let sdi = cleanGross * 0.012
            state = baseCA + mhsa + sdi
            local = 0
        case .custom:
            let rate = min(max(customStateRate, 0), 0.25)
            state = agi * rate
            local = 0
        }

        return Breakdown(gross: cleanGross, preTaxDeductions: deductions,
                         federal: federal, fica: fica, state: state, local: local, usedOverride: false)
    }

    private static func progressive(_ taxable: Double, brackets: [Bracket]) -> Double {
        guard taxable > 0 else { return 0 }
        var tax = 0.0
        var prev = 0.0
        for b in brackets {
            if taxable <= prev { break }
            let slice = min(taxable, b.upTo) - prev
            if slice > 0 { tax += slice * b.rate }
            prev = b.upTo
        }
        return tax
    }

    private static func federalStandardDeduction(_ status: FilingStatus, taxYear: Int) -> Double {
        let bump = taxYear >= 2026 ? 1.028 : 1.0
        let base: Double = switch status {
        case .single: 15_000
        case .marriedJoint: 30_000
        case .headOfHousehold: 22_500
        }
        return (base * bump / 50).rounded() * 50
    }

    private static func federalBrackets(_ status: FilingStatus, taxYear: Int) -> [Bracket] {
        // 2025 IRS brackets, gently indexed for 2026+.
        let scale = taxYear >= 2026 ? 1.028 : 1.0
        let raw: [(Double, Double)] = switch status {
        case .single:
            [(11_925, 0.10), (48_475, 0.12), (103_350, 0.22), (197_300, 0.24),
             (250_525, 0.32), (626_350, 0.35), (.infinity, 0.37)]
        case .marriedJoint:
            [(23_850, 0.10), (96_950, 0.12), (206_700, 0.22), (394_600, 0.24),
             (501_050, 0.32), (751_600, 0.35), (.infinity, 0.37)]
        case .headOfHousehold:
            [(17_000, 0.10), (64_850, 0.12), (103_350, 0.22), (197_300, 0.24),
             (250_500, 0.32), (626_350, 0.35), (.infinity, 0.37)]
        }
        return raw.map { Bracket(upTo: $0.0.isFinite ? ($0.0 * scale).rounded() : .infinity, rate: $0.1) }
    }

    private static func calculateFICA(wages: Double, status: FilingStatus, dualEarner: Bool, taxYear: Int) -> Double {
        let ssCap = taxYear >= 2026 ? 184_500.0 : 176_100.0
        let ssWageBase = (status == .marriedJoint && dualEarner) ? ssCap * 2 : ssCap
        let socialSecurity = min(wages, ssWageBase) * 0.062
        let medicare = wages * 0.0145
        let addlThreshold: Double = status == .marriedJoint ? 250_000 : 200_000
        let additionalMedicare = max(0, wages - addlThreshold) * 0.009
        return socialSecurity + medicare + additionalMedicare
    }

    /// Inverts `estimate(...)` via binary search to find the annual gross income that produces a target after-tax amount.
    static func grossForAfterTax(_ targetAfterTax: Double, preTaxDeductions: Double = 0,
                                 status: FilingStatus, jurisdiction: TaxJurisdiction,
                                 customStateRate: Double = 0.05,
                                 effectiveRateOverride: Double? = nil,
                                 itemizedDeductions: Double = 0,
                                 dualEarner: Bool = false,
                                 taxYear: Int = 2026) -> Double {
        guard targetAfterTax > 0.5 else { return 0 }
        var lo = targetAfterTax
        var hi = targetAfterTax * 3.0 + preTaxDeductions
        while estimate(gross: hi, preTaxDeductions: preTaxDeductions, status: status, jurisdiction: jurisdiction,
                       customStateRate: customStateRate, effectiveRateOverride: effectiveRateOverride,
                       itemizedDeductions: itemizedDeductions, dualEarner: dualEarner, taxYear: taxYear).afterTax < targetAfterTax {
            hi *= 1.5
            if hi > 100_000_000 { break }
        }
        for _ in 0..<28 {
            let mid = (lo + hi) * 0.5
            let net = estimate(gross: mid, preTaxDeductions: preTaxDeductions, status: status, jurisdiction: jurisdiction,
                               customStateRate: customStateRate, effectiveRateOverride: effectiveRateOverride,
                               itemizedDeductions: itemizedDeductions, dualEarner: dualEarner, taxYear: taxYear).afterTax
            if net < targetAfterTax { lo = mid } else { hi = mid }
        }
        return ((lo + hi) * 0.5 / 1_000).rounded() * 1_000
    }

    private static func nyStandardDeduction(_ status: FilingStatus) -> Double {
        switch status {
        case .single: 8_000
        case .marriedJoint: 16_050
        case .headOfHousehold: 11_200
        }
    }

    /// New York State income tax including NY's high-income supplemental rate recapture
    /// (above NY's recapture thresholds, NY taxes all taxable income at the top applicable bracket rate).
    private static func calculateNYState(taxable: Double, agi: Double, status: FilingStatus) -> Double {
        guard taxable > 0 else { return 0 }
        let brackets: [Bracket] = switch status {
        case .single:
            [Bracket(upTo: 8_500, rate: 0.04), Bracket(upTo: 11_700, rate: 0.045),
             Bracket(upTo: 13_900, rate: 0.0525), Bracket(upTo: 80_650, rate: 0.055),
             Bracket(upTo: 215_400, rate: 0.06), Bracket(upTo: 1_077_550, rate: 0.0685),
             Bracket(upTo: 5_000_000, rate: 0.0965), Bracket(upTo: 25_000_000, rate: 0.103),
             Bracket(upTo: .infinity, rate: 0.109)]
        case .marriedJoint:
            [Bracket(upTo: 17_150, rate: 0.04), Bracket(upTo: 23_600, rate: 0.045),
             Bracket(upTo: 27_900, rate: 0.0525), Bracket(upTo: 161_550, rate: 0.055),
             Bracket(upTo: 323_200, rate: 0.06), Bracket(upTo: 2_155_350, rate: 0.0685),
             Bracket(upTo: 5_000_000, rate: 0.0965), Bracket(upTo: 25_000_000, rate: 0.103),
             Bracket(upTo: .infinity, rate: 0.109)]
        case .headOfHousehold:
            [Bracket(upTo: 12_800, rate: 0.04), Bracket(upTo: 17_650, rate: 0.045),
             Bracket(upTo: 20_900, rate: 0.0525), Bracket(upTo: 107_650, rate: 0.055),
             Bracket(upTo: 269_300, rate: 0.06), Bracket(upTo: 1_616_450, rate: 0.0685),
             Bracket(upTo: 5_000_000, rate: 0.0965), Bracket(upTo: 25_000_000, rate: 0.103),
             Bracket(upTo: .infinity, rate: 0.109)]
        }
        let baseTax = progressive(taxable, brackets: brackets)
        // NY phases in flat-rate recapture smoothly over $50k above each top-bracket entry point.
        let top685Start: Double = switch status { case .single: 215_400; case .marriedJoint: 323_200; case .headOfHousehold: 269_300 }
        let top965Start: Double = switch status { case .single: 1_077_550; case .marriedJoint: 2_155_350; case .headOfHousehold: 1_616_450 }
        if agi > 25_000_000 { return max(baseTax, taxable * 0.109) }
        if agi > 5_000_000 {
            let phase = min(1, (agi - 5_000_000) / 50_000)
            let flat = taxable * 0.103
            return baseTax + max(0, flat - baseTax) * phase
        }
        if agi > top965Start {
            let phase = min(1, (agi - top965Start) / 50_000)
            let flat = taxable * 0.0965
            return baseTax + max(0, flat - baseTax) * phase
        }
        if agi > top685Start {
            let phase = min(1, (agi - top685Start) / 50_000)
            let flat = taxable * 0.0685
            return baseTax + max(0, flat - baseTax) * phase
        }
        return baseTax
    }

    private static func nycBrackets(_ status: FilingStatus) -> [Bracket] {
        switch status {
        case .single:
            [Bracket(upTo: 12_000, rate: 0.03078), Bracket(upTo: 25_000, rate: 0.03762),
             Bracket(upTo: 50_000, rate: 0.03819), Bracket(upTo: .infinity, rate: 0.03876)]
        case .marriedJoint:
            [Bracket(upTo: 21_600, rate: 0.03078), Bracket(upTo: 45_000, rate: 0.03762),
             Bracket(upTo: 90_000, rate: 0.03819), Bracket(upTo: .infinity, rate: 0.03876)]
        case .headOfHousehold:
            [Bracket(upTo: 14_400, rate: 0.03078), Bracket(upTo: 30_000, rate: 0.03762),
             Bracket(upTo: 60_000, rate: 0.03819), Bracket(upTo: .infinity, rate: 0.03876)]
        }
    }

    private static func caStandardDeduction(_ status: FilingStatus) -> Double {
        switch status {
        case .single: 5_540
        case .marriedJoint: 11_080
        case .headOfHousehold: 11_080
        }
    }

    private static func caBrackets(_ status: FilingStatus) -> [Bracket] {
        switch status {
        case .single:
            [Bracket(upTo: 10_756, rate: 0.01), Bracket(upTo: 25_499, rate: 0.02),
             Bracket(upTo: 40_245, rate: 0.04), Bracket(upTo: 55_866, rate: 0.06),
             Bracket(upTo: 70_606, rate: 0.08), Bracket(upTo: 360_659, rate: 0.093),
             Bracket(upTo: 432_787, rate: 0.103), Bracket(upTo: 721_314, rate: 0.113),
             Bracket(upTo: .infinity, rate: 0.123)]
        case .marriedJoint:
            [Bracket(upTo: 21_512, rate: 0.01), Bracket(upTo: 50_998, rate: 0.02),
             Bracket(upTo: 80_490, rate: 0.04), Bracket(upTo: 111_732, rate: 0.06),
             Bracket(upTo: 141_212, rate: 0.08), Bracket(upTo: 721_318, rate: 0.093),
             Bracket(upTo: 865_574, rate: 0.103), Bracket(upTo: 1_442_628, rate: 0.113),
             Bracket(upTo: .infinity, rate: 0.123)]
        case .headOfHousehold:
            [Bracket(upTo: 21_527, rate: 0.01), Bracket(upTo: 51_000, rate: 0.02),
             Bracket(upTo: 65_744, rate: 0.04), Bracket(upTo: 81_364, rate: 0.06),
             Bracket(upTo: 96_107, rate: 0.08), Bracket(upTo: 490_493, rate: 0.093),
             Bracket(upTo: 588_593, rate: 0.103), Bracket(upTo: 980_987, rate: 0.113),
             Bracket(upTo: .infinity, rate: 0.123)]
        }
    }
}

// MARK: - Layered Means Analysis

/// Combines measured `CashFlowData` with an optional `CompProfile` to answer three layered questions:
/// 0. What does life actually cost ex-taxes (and what does that require in retirement)?
/// 1. Did you live within after-tax cash comp (base + bonus)?
/// 2. With RSUs and investment payouts layered on, how much real cash is left to invest?
struct MeansAnalysis {
    enum Verdict: Equatable { case within, even, over, unknown }

    /// Retirement spending lens options.
    enum BurnLens: String, CaseIterable, Identifiable {
        case all = "All Spending"
        case steady = "Steady"
        case exTrips = "Ex-Trips"
        case needsOnly = "Needs Only"
        var id: String { rawValue }
    }

    let profile: CompProfile?
    let comp: CompYear
    let isYearSpecific: Bool
    /// Scale factor applied to annual comp for the stretch (1.0 for 12 months; monthSpan / 12.0 for shorter stretches).
    let scale: Double
    let monthSpan: Int
    let taxYear: Int

    // Annualized ex-tax spending (for retirement lens) and period spending (for waterfall).
    let periodSpending: Double
    let periodNeeds: Double
    let periodChoices: Double
    let periodTrips: Double
    let periodOneOffs: Double
    let periodSteady: Double
    let annualizedSpending: Double
    let annualizedNeeds: Double
    let annualizedChoices: Double
    let annualizedTrips: Double
    let annualizedOneOffs: Double
    let annualizedSteady: Double

    // Full-year tax breakdowns (for display and incremental math).
    let baseBreakdown: TaxEngine.Breakdown
    let cashCompBreakdown: TaxEngine.Breakdown
    let earnedCompBreakdown: TaxEngine.Breakdown

    // Period-scaled after-tax layers (apples-to-apples with `periodSpending`).
    let afterTaxBase: Double
    let afterTaxBonus: Double
    let afterTaxCashComp: Double
    let afterTaxRSUVests: Double
    let afterTaxRSUDividends: Double
    let afterTaxTotalComp: Double

    // Measured investment & tax cash flows from bank statements for the stretch.
    let measuredBankPay: Double
    let measuredBankTaxes: Double
    let measuredInvestmentPayouts: Double
    let measuredLoanInterest: Double
    let measuredInvested: Double

    // Estimated net investment payouts & full free cash available to invest.
    let estimatedInvestmentTax: Double
    let afterTaxInvestmentPayouts: Double
    /// Full economic cash available to save/invest across cash comp + investment payouts (excluding illiquid/held RSUs if desired, or shown separately).
    let cashAvailableToInvestFromCashComp: Double
    let cashAvailableToInvestTotal: Double
    /// Total economic surplus including RSU vests + net investment payouts.
    let totalWealthSurplus: Double

    // Tax tie-out: how bank checking deposits + bank tax bills compare to modeled after-tax cash comp.
    let bankPayMinusBankTaxes: Double
    /// Positive means checking deposits were higher than true after-tax cash comp (typical when bonuses are underwithheld or RSU dividends hit payroll).
    let bankVsModeledCashCompDiff: Double

    var hasCompProfile: Bool { profile != nil && comp.hasAnyComp }
    var hasBonus: Bool { comp.cashBonus > 0.5 }
    var hasEquity: Bool { comp.hasEquity }
    var isProrated: Bool { abs(scale - 1.0) > 0.001 }

    // Core gaps (period-scaled).
    var baseGap: Double { afterTaxBase - periodSpending }
    var cashCompGap: Double { afterTaxCashComp - periodSpending }
    var totalCompGap: Double { afterTaxTotalComp - periodSpending }

    var cashCompVerdict: Verdict {
        guard hasCompProfile, afterTaxCashComp > 0.5 else { return .unknown }
        if abs(cashCompGap) < afterTaxCashComp * 0.01 { return .even }
        return cashCompGap > 0 ? .within : .over
    }

    var cashCompSavingsRate: Double {
        afterTaxCashComp > 0.5 ? cashCompGap / afterTaxCashComp : 0
    }

    var totalCompSavingsRate: Double {
        afterTaxTotalComp > 0.5 ? totalCompGap / afterTaxTotalComp : 0
    }

    /// Annual ex-tax burn for a given retirement lens.
    func annualBurn(for lens: BurnLens) -> Double {
        switch lens {
        case .all: annualizedSpending
        case .steady: annualizedSteady
        case .exTrips: max(0, annualizedSpending - annualizedTrips)
        case .needsOnly: annualizedNeeds
        }
    }

    /// Pre-tax annual income required in retirement to fund `annualBurn(for:)` after taxes.
    func preTaxIncomeNeeded(for lens: BurnLens, retirementTaxRate: Double) -> Double {
        Self.preTaxIncome(forAnnualSpend: annualBurn(for: lens), retirementTaxRate: retirementTaxRate)
    }

    /// Portfolio size required at `withdrawalRate` to produce the needed pre-tax income.
    func portfolioNeeded(for lens: BurnLens, retirementTaxRate: Double, withdrawalRate: Double) -> Double {
        Self.capitalEquivalent(annualSpend: annualBurn(for: lens), retirementTaxRate: retirementTaxRate, withdrawalRate: withdrawalRate)
    }

    static func preTaxIncome(forAnnualSpend spend: Double, retirementTaxRate: Double) -> Double {
        let rate = min(max(retirementTaxRate, 0), 0.70)
        return max(0, spend) / max(0.01, 1.0 - rate)
    }

    /// Capital required to fund an annual ex-tax spending slice indefinitely at the given retirement tax and draw rates.
    static func capitalEquivalent(annualSpend: Double, retirementTaxRate: Double, withdrawalRate: Double) -> Double {
        let preTax = preTaxIncome(forAnnualSpend: annualSpend, retirementTaxRate: retirementTaxRate)
        return preTax / max(0.01, withdrawalRate)
    }

    /// Annualized net investment payouts (dividends & distributions after estimated investment tax).
    var annualizedAfterTaxInvestments: Double {
        afterTaxInvestmentPayouts * (12.0 / Double(max(1, monthSpan)))
    }

    /// Fraction of an annual ex-tax burn already covered by measured after-tax investment payouts ("Crossover Meter").
    func investmentCoverageRate(forBurn burn: Double) -> Double {
        guard burn > 0.5 else { return 0 }
        return max(0, annualizedAfterTaxInvestments / burn)
    }

    /// Recomputes true progressive Federal + FICA + State + Local taxes at a fractional bonus (e.g. 0.75, 0.50, 0.0).
    struct BonusStressResult: Equatable {
        let bonusFraction: Double
        let grossCashComp: Double
        let effectiveTaxRate: Double
        let afterTaxCashComp: Double
        let gap: Double
        let savingsRate: Double
        var isWithin: Bool { gap >= -afterTaxCashComp * 0.01 }
    }

    func stressTest(bonusFraction: Double) -> BonusStressResult {
        let p = profile ?? CompProfile()
        let frac = min(max(bonusFraction, 0), 1.5)
        let stressedGross = max(0, comp.baseSalary) + max(0, comp.cashBonus) * frac
        let tax = TaxEngine.estimate(
            gross: stressedGross,
            preTaxDeductions: comp.preTaxDeductions,
            status: p.filingStatus,
            jurisdiction: p.jurisdiction,
            customStateRate: p.customStateRate,
            effectiveRateOverride: p.effectiveRateOverride,
            itemizedDeductions: p.itemizedDeductions,
            dualEarner: p.dualEarner,
            taxYear: taxYear
        )
        let periodAfterTax = tax.afterTax * scale
        let gap = periodAfterTax - periodSpending
        let rate = periodAfterTax > 0.5 ? gap / periodAfterTax : 0
        return BonusStressResult(
            bonusFraction: frac,
            grossCashComp: stressedGross * scale,
            effectiveTaxRate: tax.effectiveRate,
            afterTaxCashComp: periodAfterTax,
            gap: gap,
            savingsRate: rate
        )
    }

    /// Mid-year runway & pace for an in-progress calendar year (< 12 months).
    struct YTDPace: Equatable {
        let monthsElapsed: Int
        let monthsRemaining: Int
        let annualAfterTaxCashComp: Double
        let ytdSpending: Double
        let pctOfYearElapsed: Double
        let pctOfCompSpent: Double
        /// Positive means spending is running below prorated annual after-tax cash comp.
        let aheadOfPace: Double
        /// Monthly ex-tax spending cap for the remaining months to stay break-even on the full year.
        let remainingMonthlyBreakEven: Double
        /// Monthly ex-tax spending cap for the remaining months to finish the year with a 25% savings rate.
        let remainingMonthlyAt25PctSave: Double
    }

    var ytdPace: YTDPace? {
        guard hasCompProfile, monthSpan >= 1, monthSpan < 12, cashCompBreakdown.afterTax > 0.5 else { return nil }
        let annualNet = cashCompBreakdown.afterTax
        let remaining = 12 - monthSpan
        let elapsedFrac = Double(monthSpan) / 12.0
        let spentFrac = periodSpending / annualNet
        let ahead = (annualNet * elapsedFrac) - periodSpending
        let remBreakEven = max(0, (annualNet - periodSpending) / Double(remaining))
        let remSave25 = max(0, (annualNet * 0.75 - periodSpending) / Double(remaining))
        return YTDPace(
            monthsElapsed: monthSpan,
            monthsRemaining: remaining,
            annualAfterTaxCashComp: annualNet,
            ytdSpending: periodSpending,
            pctOfYearElapsed: elapsedFrac,
            pctOfCompSpent: spentFrac,
            aheadOfPace: ahead,
            remainingMonthlyBreakEven: remBreakEven,
            remainingMonthlyAt25PctSave: remSave25
        )
    }

    /// Pure constructor from measured `CashFlowData` and an optional `CompProfile`.
    static func build(data: CashFlowData, profile: CompProfile?) -> MeansAnalysis {
        let span = max(1, data.monthSpan)
        let scale = Double(span) / 12.0
        let annualFactor = 12.0 / Double(span)

        let targetYear: Int? = {
            if case .year(let y) = data.period, data.months.count != 1 { return y }
            if data.months.count == 1, let only = data.months.first { return only.year }
            return nil
        }()
        let taxYear = targetYear ?? data.months.last?.year ?? Calendar.current.component(.year, from: .now)

        let resolved: (comp: CompYear, isYearSpecific: Bool) = profile?.comp(forYear: targetYear) ?? (comp: CompYear(), isYearSpecific: false)
        let comp = resolved.comp
        let p = profile ?? CompProfile()

        // 1. Base-only tax breakdown (with pre-tax deductions applied against base).
        let baseTax = TaxEngine.estimate(
            gross: comp.baseSalary,
            preTaxDeductions: comp.preTaxDeductions,
            status: p.filingStatus,
            jurisdiction: p.jurisdiction,
            customStateRate: p.customStateRate,
            effectiveRateOverride: p.effectiveRateOverride,
            itemizedDeductions: p.itemizedDeductions,
            dualEarner: p.dualEarner,
            taxYear: taxYear
        )

        // 2. Full Cash Comp (Base + Cash Bonus) tax breakdown.
        let cashCompTax = TaxEngine.estimate(
            gross: comp.grossCashComp,
            preTaxDeductions: comp.preTaxDeductions,
            status: p.filingStatus,
            jurisdiction: p.jurisdiction,
            customStateRate: p.customStateRate,
            effectiveRateOverride: p.effectiveRateOverride,
            itemizedDeductions: p.itemizedDeductions,
            dualEarner: p.dualEarner,
            taxYear: taxYear
        )

        // 3. Incremental equity:
        //    - RSU dividends are ordinary income stacked on top of cash comp.
        //    - Gross RSU vests are stacked on top of cash comp + RSU dividends; net-settled RSUs are already post-tax.
        let grossExtraOrdinary = max(0, comp.rsuDividends) + (comp.rsuIsNetSettled ? 0 : max(0, comp.rsuVests))
        let withDivsTax = TaxEngine.estimate(
            gross: comp.grossCashComp + max(0, comp.rsuDividends),
            preTaxDeductions: comp.preTaxDeductions,
            status: p.filingStatus,
            jurisdiction: p.jurisdiction,
            customStateRate: p.customStateRate,
            effectiveRateOverride: p.effectiveRateOverride,
            itemizedDeductions: p.itemizedDeductions,
            dualEarner: p.dualEarner,
            taxYear: taxYear
        )
        let fullEarnedTax = TaxEngine.estimate(
            gross: comp.grossCashComp + grossExtraOrdinary,
            preTaxDeductions: comp.preTaxDeductions,
            status: p.filingStatus,
            jurisdiction: p.jurisdiction,
            customStateRate: p.customStateRate,
            effectiveRateOverride: p.effectiveRateOverride,
            itemizedDeductions: p.itemizedDeductions,
            dualEarner: p.dualEarner,
            taxYear: taxYear
        )

        let annualAfterTaxBase = baseTax.afterTax
        let annualAfterTaxCashComp = cashCompTax.afterTax
        let annualAfterTaxBonus = max(0, annualAfterTaxCashComp - annualAfterTaxBase)
        let annualAfterTaxRSUDividends = max(0, withDivsTax.afterTax - annualAfterTaxCashComp)
        let annualAfterTaxRSUVests: Double = comp.rsuIsNetSettled
            ? max(0, comp.rsuVests)
            : max(0, fullEarnedTax.afterTax - withDivsTax.afterTax)
        let annualAfterTaxTotalComp = annualAfterTaxCashComp + annualAfterTaxRSUDividends + annualAfterTaxRSUVests

        let periodAfterTaxBase = annualAfterTaxBase * scale
        let periodAfterTaxBonus = annualAfterTaxBonus * scale
        let periodAfterTaxCashComp = annualAfterTaxCashComp * scale
        let periodAfterTaxRSUDivs = annualAfterTaxRSUDividends * scale
        let periodAfterTaxRSUVests = annualAfterTaxRSUVests * scale
        let periodAfterTaxTotalComp = annualAfterTaxTotalComp * scale

        // Investment payouts & estimated investment tax (e.g. dividends & partnership distributions).
        let invRate = min(max(p.investmentTaxRate, 0), 0.65)
        let estInvTax = max(0, data.fromInvestments) * invRate
        let netInvPayouts = max(0, data.fromInvestments - estInvTax - max(0, data.loanInterest))

        let cashCompSurplus = periodAfterTaxCashComp - data.spending
        let cashAvailableTotal = cashCompSurplus + periodAfterTaxRSUDivs + netInvPayouts
        let totalWealthSurplus = periodAfterTaxTotalComp + netInvPayouts - data.spending

        let bankNet = data.income - data.taxes
        let bankVsModeled = data.income - periodAfterTaxCashComp

        return MeansAnalysis(
            profile: (profile?.isConfigured == true) ? profile : nil,
            comp: comp,
            isYearSpecific: resolved.isYearSpecific,
            scale: scale,
            monthSpan: span,
            taxYear: taxYear,
            periodSpending: data.spending,
            periodNeeds: data.neededSpending,
            periodChoices: data.optionalNonStorySpending,
            periodTrips: data.storySpending,
            periodOneOffs: data.oneOffSpending,
            periodSteady: data.steadySpending,
            annualizedSpending: data.spending * annualFactor,
            annualizedNeeds: data.neededSpending * annualFactor,
            annualizedChoices: data.optionalNonStorySpending * annualFactor,
            annualizedTrips: data.storySpending * annualFactor,
            annualizedOneOffs: data.oneOffSpending * annualFactor,
            annualizedSteady: data.steadySpending * annualFactor,
            baseBreakdown: baseTax,
            cashCompBreakdown: cashCompTax,
            earnedCompBreakdown: fullEarnedTax,
            afterTaxBase: periodAfterTaxBase,
            afterTaxBonus: periodAfterTaxBonus,
            afterTaxCashComp: periodAfterTaxCashComp,
            afterTaxRSUVests: periodAfterTaxRSUVests,
            afterTaxRSUDividends: periodAfterTaxRSUDivs,
            afterTaxTotalComp: periodAfterTaxTotalComp,
            measuredBankPay: data.income,
            measuredBankTaxes: data.taxes,
            measuredInvestmentPayouts: data.fromInvestments,
            measuredLoanInterest: data.loanInterest,
            measuredInvested: data.built,
            estimatedInvestmentTax: estInvTax,
            afterTaxInvestmentPayouts: netInvPayouts,
            cashAvailableToInvestFromCashComp: cashCompSurplus,
            cashAvailableToInvestTotal: cashAvailableTotal,
            totalWealthSurplus: totalWealthSurplus,
            bankPayMinusBankTaxes: bankNet,
            bankVsModeledCashCompDiff: bankVsModeled
        )
    }
}

// MARK: - Multi-Year Burn & Savings History

/// Pure multi-year summary of ex-tax burn vs. means across every calendar year in the library.
struct MultiYearMeans {
    struct YearRow: Identifiable, Equatable {
        var id: Int { year }
        let year: Int
        let months: Int
        let spending: Double
        let annualizedSpending: Double
        let steadySpending: Double
        let tripsSpending: Double
        let needsSpending: Double
        /// After-tax cash comp when CompProfile is set, otherwise measured bank pay.
        let means: Double
        let usesCompProfile: Bool
        var gap: Double { means - spending }
        var savingsRate: Double { means > 0.5 ? gap / means : 0 }
        var isPartial: Bool { months < 12 }
    }

    let rows: [YearRow]
    /// Average annualized ex-tax spending across all years with at least 6 months of data (or all years if fewer).
    let averageAnnualBurn: Double
    let averageAnnualSteady: Double
    let averageAnnualExTrips: Double
    let averageAnnualNeeds: Double
    let yearsAveraged: Int

    @MainActor
    static func build(store: BudgetStore, owner: String? = nil) -> MultiYearMeans {
        let years = Array(Set(store.months.map(\.year))).sorted(by: >)
        let profile = store.compProfile
        var rows: [YearRow] = []
        for y in years {
            let cf = CashFlowData(store: store, period: .year(y), owner: owner)
            guard cf.monthSpan > 0 else { continue }
            let analysis = MeansAnalysis.build(data: cf, profile: profile)
            let useComp = analysis.hasCompProfile && analysis.afterTaxCashComp > 0.5
            rows.append(YearRow(
                year: y,
                months: cf.monthSpan,
                spending: cf.spending,
                annualizedSpending: analysis.annualizedSpending,
                steadySpending: analysis.annualizedSteady,
                tripsSpending: analysis.annualizedTrips,
                needsSpending: analysis.annualizedNeeds,
                means: useComp ? analysis.afterTaxCashComp : cf.income,
                usesCompProfile: useComp
            ))
        }
        let substantive = rows.filter { $0.months >= 6 }
        let pool = substantive.isEmpty ? rows : substantive
        let count = pool.count
        let avgAll = count > 0 ? pool.reduce(0) { $0 + $1.annualizedSpending } / Double(count) : 0
        let avgSteady = count > 0 ? pool.reduce(0) { $0 + $1.steadySpending } / Double(count) : 0
        let avgExTrips = count > 0 ? pool.reduce(0) { $0 + max(0, $1.annualizedSpending - $1.tripsSpending) } / Double(count) : 0
        let avgNeeds = count > 0 ? pool.reduce(0) { $0 + $1.needsSpending } / Double(count) : 0
        return MultiYearMeans(rows: rows, averageAnnualBurn: avgAll, averageAnnualSteady: avgSteady,
                              averageAnnualExTrips: avgExTrips, averageAnnualNeeds: avgNeeds, yearsAveraged: count)
    }

    func averageBurn(for lens: MeansAnalysis.BurnLens) -> Double {
        switch lens {
        case .all: averageAnnualBurn
        case .steady: averageAnnualSteady
        case .exTrips: averageAnnualExTrips
        case .needsOnly: averageAnnualNeeds
        }
    }
}

// MARK: - Payroll Auto-Detection from Statements

/// Inspects measured `Income` deposits over the trailing 12 months to separate regular paychecks
/// from lump-sum bonus spikes, and backs out estimated gross base & bonus via `TaxEngine`.
enum PayrollDetector {
    struct Estimate: Equatable {
        let regularCount: Int
        let annualNetBase: Double
        let lumpSumCount: Int
        let annualNetBonus: Double
        let estimatedGrossBase: Double
        let estimatedGrossBonus: Double
        let employerHint: String?
    }

    static func detect(in transactions: [Transaction], status: FilingStatus, jurisdiction: TaxJurisdiction,
                       customStateRate: Double = 0.05, effectiveRateOverride: Double? = nil,
                       itemizedDeductions: Double = 0, dualEarner: Bool = false) -> Estimate? {
        let deposits = transactions.filter { $0.isIncome && $0.amount < -100 }
        guard let latestMonth = deposits.map(\.month).max() else { return nil }
        let cutoff = latestMonth.adding(-11)
        let recent = deposits.filter { $0.month >= cutoff && $0.month <= latestMonth }
        guard recent.count >= 4 else { return nil }

        // Focus on the largest employer/payer by total deposit volume so small miscellaneous credits don't skew median.
        let byMerchant = Dictionary(grouping: recent, by: \.merchantKey)
        guard let primaryGroup = byMerchant.values.max(by: {
            $0.reduce(0) { $0 + (-$1.amount) } < $1.reduce(0) { $0 + (-$1.amount) }
        }) else { return nil }

        let amounts = primaryGroup.map { -$0.amount }.sorted()
        let median = amounts[amounts.count / 2]
        guard median > 100 else { return nil }

        // Lump-sum spikes (e.g. annual cash bonus) stand out clearly above regular paychecks (>= 2.5x median).
        let regulars = primaryGroup.filter { -$0.amount < median * 2.5 }
        let lumps = primaryGroup.filter { -$0.amount >= median * 2.5 }
        guard !regulars.isEmpty else { return nil }

        let monthsCovered = max(1, Set(recent.map(\.month)).count)
        let regularNetRaw = regulars.reduce(0.0) { $0 + (-$1.amount) }
        let annualNetBase = monthsCovered >= 10 ? regularNetRaw : regularNetRaw * (12.0 / Double(monthsCovered))
        let annualNetBonus = lumps.reduce(0.0) { $0 + (-$1.amount) }

        let grossBase = TaxEngine.grossForAfterTax(
            annualNetBase, status: status, jurisdiction: jurisdiction,
            customStateRate: customStateRate, effectiveRateOverride: effectiveRateOverride,
            itemizedDeductions: itemizedDeductions, dualEarner: dualEarner
        )
        let grossTotal = TaxEngine.grossForAfterTax(
            annualNetBase + annualNetBonus, status: status, jurisdiction: jurisdiction,
            customStateRate: customStateRate, effectiveRateOverride: effectiveRateOverride,
            itemizedDeductions: itemizedDeductions, dualEarner: dualEarner
        )
        let grossBonus = annualNetBonus > 0.5 ? max(0, grossTotal - grossBase) : 0

        return Estimate(
            regularCount: regulars.count,
            annualNetBase: annualNetBase,
            lumpSumCount: lumps.count,
            annualNetBonus: annualNetBonus,
            estimatedGrossBase: grossBase,
            estimatedGrossBonus: grossBonus,
            employerHint: primaryGroup.first?.merchant
        )
    }
}
