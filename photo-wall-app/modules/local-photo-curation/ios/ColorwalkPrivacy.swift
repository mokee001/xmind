// OCR patterns supplied with colorwalk_model_1 0.8.1. Text stays on device.
import Foundation

enum ColorwalkPrivacy {
  static let patterns = [
    #"(?<!\d)(?:\+?86[\s-]*)?1[3-9](?:[\s-]*\d){9}(?!\d)"#,
    #"(?<![\dA-Z])(?:[1-9]\d{5}(?:18|19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dX]|[1-9]\d{14})(?![\dA-Z])"#,
    #"(?<!\d)\d(?:[ \t-]*\d){12,18}(?![ \t-]*\d)"#,
    #"[A-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?(?:\.[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?)+"#,
    #"密码|密碼|口令|验证码|驗證碼|动态码|動態碼|助记词|助記詞|私钥|私鑰|\b(?:password|passwd|passcode|secret[ _-]?key|api[ _-]?key|one[ -]?time[ -]?password|OTP)\b"#,
    #"账户|帳戶|账号|帳號|开户|開戶|收款人|持卡人|\b(?:account[ _-]?(?:number|no|id)|IBAN|cardholder|beneficiary)\b"#,
    #"财务|財務|银行卡|銀行卡|信用卡|账单|帳單|对账|對帳|余额|餘額|转账|轉帳|汇款|匯款|银行流水|銀行流水|工资单|工資單|\b(?:bank[ -]?statement|credit[ -]?card|debit[ -]?card|balance|payroll|financial[ -]?statement)\b"#,
    #"病历|病歷|诊断|診斷|处方|處方|患者|检验报告|檢驗報告|检查报告|檢查報告|住院|门诊|門診|医保|醫保|\b(?:medical[ -]?record|patient|diagnosis|prescription|lab[ -]?(?:result|report))\b"#,
    #"身份证|身份證|护照|護照|驾驶证|駕駛證|社保号|社保號|\b(?:passport|social[ -]?security|driver.?s[ -]?license)\b"#
  ]
}
