import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../providers/draft_provider.dart';
import '../../providers/apply_data_provider.dart';
import '../../data/models/gender_option.dart';
import '../../data/models/district.dart';
import '../../widgets/load_error_retry_widget.dart';
import '../../widgets/spring_bottom_sheet.dart';

// ─────────────────────────────────────────────────────────
//  Main Widget
// ─────────────────────────────────────────────────────────
class Step2ApplicantDetailsScreen extends StatefulWidget {
  final VoidCallback onNext;
  final VoidCallback onBack;

  const Step2ApplicantDetailsScreen({
    super.key,
    required this.onNext,
    required this.onBack,
  });

  @override
  State<Step2ApplicantDetailsScreen> createState() =>
      _Step2ApplicantDetailsScreenState();
}

class _Step2ApplicantDetailsScreenState
    extends State<Step2ApplicantDetailsScreen> {
  final _formKey = GlobalKey<FormState>();

  // Controllers
  final _fullNameController = TextEditingController();
  final _villageTownController = TextEditingController();
  final _phoneController = TextEditingController();

  // State
  String _gender = 'Male';
  String? _districtId;
  String _districtName = '';

  late Future<List<GenderOption>> _genderOptionsFuture;
  late Future<List<District>> _districtsFuture;

  // DOB – stored as separate parts for the Cupertino wheel pickers
  late int _dobYear;
  late int _dobMonth;
  late int _dobDay;
  bool _dobSelected = false; // true once user confirms the picker

  // ── Cupertino scroll controllers ───────────────────
  late final FixedExtentScrollController _monthCtrl;
  late final FixedExtentScrollController _dayCtrl;
  late final FixedExtentScrollController _yearCtrl;

  // ── Static helper lists ──────────────────────────────
  static final List<int> _years = List<int>.generate(
    DateTime.now().year - 1919,
    (i) => 1920 + i,
  ).reversed.toList();

  static const List<String> _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  List<int> get _daysInMonth {
    final days = DateUtils.getDaysInMonth(_dobYear, _dobMonth);
    return List<int>.generate(days, (i) => i + 1);
  }

  // ── Derived DOB display string ───────────────────────
  String get _dobDisplay =>
      '$_dobYear-${_dobMonth.toString().padLeft(2, '0')}-${_dobDay.toString().padLeft(2, '0')}';

  // ── Women & Children eligibility → gender locked to Female ──
  /// True when the draft's eligibility category is Women & Children. Read
  /// live from the draft (not cached in initState) so the lock stays correct
  /// even if the user navigates back to Step 1 and changes the category.
  bool get _genderLocked {
    final code =
        Provider.of<DraftProvider>(context, listen: false).draft?.categoryCode;
    return code == 'WOMAN' || code == 'CAT_WOMEN';
  }

  /// Gender shown/used by the form — forced to Female when the eligibility
  /// category is Women & Children (gender is part of that category's
  /// eligibility criteria under Sec 12(c)).
  String get _effectiveGender => _genderLocked ? 'Female' : _gender;

  // ─────────────────────────────────────────────────────
  //  Lifecycle
  // ─────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();

    final applyDataProvider = Provider.of<ApplyDataProvider>(context, listen: false);
    _genderOptionsFuture = applyDataProvider.getGenderOptions();
    _districtsFuture = applyDataProvider.getDistricts();

    // Default DOB anchor: 25 years ago
    final anchor = DateTime.now().subtract(const Duration(days: 365 * 25));
    _dobYear = anchor.year;
    _dobMonth = anchor.month;
    _dobDay = anchor.day;

    final draft = Provider.of<DraftProvider>(context, listen: false).draft;

    if (draft != null) {
      _fullNameController.text = draft.fullName;
      _gender = draft.gender;
      _villageTownController.text = draft.villageTown;
      _districtId = draft.districtId;
      _districtName = draft.districtName;
      _phoneController.text = draft.phone;

      // Parse existing DOB from draft
      if (draft.dob != null && draft.dob!.isNotEmpty) {
        final parsed = DateTime.tryParse(draft.dob!);
        if (parsed != null) {
          _dobYear = parsed.year;
          _dobMonth = parsed.month;
          _dobDay = parsed.day;
          _dobSelected = true;
        }
      }
    }

    _monthCtrl = FixedExtentScrollController(initialItem: _dobMonth - 1);
    _dayCtrl = FixedExtentScrollController(initialItem: _dobDay - 1);
    _yearCtrl = FixedExtentScrollController(
      initialItem: _years.indexOf(_dobYear).clamp(0, _years.length - 1),
    );
  }

  @override
  void dispose() {
    _fullNameController.dispose();
    _villageTownController.dispose();
    _phoneController.dispose();
    _monthCtrl.dispose();
    _dayCtrl.dispose();
    _yearCtrl.dispose();
    super.dispose();
  }

  // ─────────────────────────────────────────────────────
  //  Save & advance
  // ─────────────────────────────────────────────────────
  void _saveAndNext() {
    if (!_formKey.currentState!.validate()) return;

    final draftProvider = Provider.of<DraftProvider>(context, listen: false);
    draftProvider.updateApplicantDetails(
      fullName: _fullNameController.text.trim(),
      gender: _effectiveGender,
      dob: _dobSelected ? _dobDisplay : null,
      villageTown: _villageTownController.text.trim(),
      districtId: _districtId ?? '',
      districtName: _districtName,
      email: draftProvider.draft?.email ?? '',
      phone: _phoneController.text.trim(),
    );

    widget.onNext();
  }

  void _retryLoadDistricts() {
    setState(() {
      _districtsFuture = Provider.of<ApplyDataProvider>(
        context,
        listen: false,
      ).getDistricts();
    });
  }

  // ─────────────────────────────────────────────────────
  //  DOB Cupertino wheel picker – modal bottom sheet
  // ─────────────────────────────────────────────────────
  void _openDobModal() {
    FocusManager.instance.primaryFocus?.unfocus();
    int tempYear = _dobYear;
    int tempMonth = _dobMonth;
    int tempDay = _dobDay;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDark
        ? AppColors.textPrimaryDark
        : AppColors.textPrimaryLight;
    final bgColor = isDark ? AppColors.darkSurface : Colors.white;
    final labelColor = AppColors.primaryBlue;

    void clampTemp(StateSetter setModalState) {
      final maxDay = DateUtils.getDaysInMonth(tempYear, tempMonth);
      if (tempDay > maxDay) {
        tempDay = maxDay;
        _dayCtrl.jumpToItem(tempDay - 1);
      }
    }

    showSpringBottomSheet<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Container(
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 24,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // ── Drag handle ─────────────────────────
                  Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 4),
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.borderDark
                            : AppColors.borderLight,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),

                  // ── Title row ───────────────────────────
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.cake_outlined,
                          color: AppColors.primaryBlue,
                          size: 22,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Select Date of Birth',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: textColor,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const Divider(height: 1),

                  // ── Column labels ───────────────────────
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 4,
                          child: Text(
                            'MONTH',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                              color: labelColor,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            'DAY',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                              color: labelColor,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Text(
                            'YEAR',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                              color: labelColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // ── Wheel pickers (Optimized font sizes & itemExtent) ──
                  SizedBox(
                    height: 230,
                    child: Row(
                      children: [
                        // Month
                        Expanded(
                          flex: 4,
                          child: CupertinoPicker(
                            scrollController: _monthCtrl,
                            itemExtent: 48,
                            magnification: 1.15,
                            useMagnifier: true,
                            squeeze: 1.1,
                            diameterRatio: 1.3,
                            selectionOverlay:
                                const CupertinoPickerDefaultSelectionOverlay(
                                  capStartEdge: true,
                                  capEndEdge: false,
                                ),
                            onSelectedItemChanged: (idx) {
                              setModalState(() {
                                tempMonth = idx + 1;
                                clampTemp(setModalState);
                              });
                            },
                            children: _monthNames
                                .map(
                                  (m) => Center(
                                    child: Text(
                                      m,
                                      style: TextStyle(
                                        fontSize: 18,
                                        color: textColor,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                        ),
                        // Day
                        Expanded(
                          flex: 2,
                          child: CupertinoPicker(
                            scrollController: _dayCtrl,
                            itemExtent: 48,
                            magnification: 1.15,
                            useMagnifier: true,
                            squeeze: 1.1,
                            diameterRatio: 1.3,
                            selectionOverlay:
                                const CupertinoPickerDefaultSelectionOverlay(
                                  capStartEdge: false,
                                  capEndEdge: false,
                                ),
                            onSelectedItemChanged: (idx) {
                              setModalState(() => tempDay = idx + 1);
                            },
                            children: _daysInMonth
                                .map(
                                  (d) => Center(
                                    child: Text(
                                      '$d',
                                      style: TextStyle(
                                        fontSize: 18,
                                        color: textColor,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                        ),
                        // Year
                        Expanded(
                          flex: 3,
                          child: CupertinoPicker(
                            scrollController: _yearCtrl,
                            itemExtent: 48,
                            magnification: 1.15,
                            useMagnifier: true,
                            squeeze: 1.1,
                            diameterRatio: 1.3,
                            selectionOverlay:
                                const CupertinoPickerDefaultSelectionOverlay(
                                  capStartEdge: false,
                                  capEndEdge: true,
                                ),
                            onSelectedItemChanged: (idx) {
                              setModalState(() {
                                tempYear = _years[idx];
                                clampTemp(setModalState);
                              });
                            },
                            children: _years
                                .map(
                                  (y) => Center(
                                    child: Text(
                                      '$y',
                                      style: TextStyle(
                                        fontSize: 18,
                                        color: textColor,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const Divider(height: 1),

                  // ── Action buttons ──────────────────────
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      14,
                      16,
                      14 + MediaQuery.of(ctx).padding.bottom,
                    ),
                    child: Row(
                      children: [
                        // Cancel
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(ctx),
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(
                                color: isDark
                                    ? AppColors.borderDark
                                    : AppColors.borderLight,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 14),
                            ),
                            child: Text(
                              'Cancel',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                                color: textColor,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        // Confirm
                        Expanded(
                          flex: 2,
                          child: ElevatedButton(
                            onPressed: () {
                              setState(() {
                                _dobYear = tempYear;
                                _dobMonth = tempMonth;
                                _dobDay = tempDay;
                                _dobSelected = true;
                              });
                              Navigator.pop(ctx);
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primaryBlue,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              elevation: 2,
                            ),
                            child: const Text(
                              'Confirm',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  // ─────────────────────────────────────────────────────
  //  Section label helper
  // ─────────────────────────────────────────────────────
  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8, top: 4),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.8,
        color: AppColors.primaryBlue,
      ),
    ),
  );

  // ─────────────────────────────────────────────────────
  //  Build
  // ─────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryTxt = isDark
        ? AppColors.textPrimaryDark
        : AppColors.textPrimaryLight;
    final secondTxt = isDark
        ? AppColors.textSecondaryDark
        : AppColors.textSecondaryLight;
    final surfaceColor = isDark ? AppColors.darkSurface : Colors.white;
    final borderColor = isDark ? AppColors.borderDark : AppColors.borderLight;

    return Form(
      key: _formKey,
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Header ───────────────────────────────────
                  Text(
                    'Personal Information',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: primaryTxt,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Fill in the applicant\'s personal details accurately.',
                    style: TextStyle(fontSize: 13, color: secondTxt),
                  ),
                  const SizedBox(height: 24),

                  // ── Full Name ─────────────────────────────────
                  _sectionLabel('APPLICANT NAME'),
                  TextFormField(
                    controller: _fullNameController,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      hintText: 'Enter full name',
                      prefixIcon: Icon(Icons.person_outline_rounded),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Full name is required'
                        : null,
                  ),
                  const SizedBox(height: 20),

                  // ── Gender Pill Selector ──────────────────────
                  _sectionLabel('GENDER'),
                  FutureBuilder<List<GenderOption>>(
                    future: _genderOptionsFuture,
                    builder: (context, snapshot) {
                      final options = snapshot.data ?? const <GenderOption>[];
                      if (options.isEmpty && snapshot.connectionState != ConnectionState.waiting) {
                        return const Text('No gender options available');
                      }
                      return _GenderPillSelector(
                        selected: _effectiveGender,
                        isDark: isDark,
                        options: options,
                        locked: _genderLocked,
                        resolveIcon: Provider.of<ApplyDataProvider>(context, listen: false).resolveIcon,
                        onChanged: (val) => setState(() => _gender = val),
                      );
                    },
                  ),
                  if (_genderLocked) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          size: 13,
                          color: secondTxt,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            'Gender is auto-selected as Female based on your eligibility (Women & Children category).',
                            style: TextStyle(fontSize: 11, color: secondTxt),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 20),

                  // ── Date of Birth ─────────────────────────────
                  _sectionLabel('DATE OF BIRTH'),
                  _DobTriggerButton(
                    dobDisplay: _dobSelected ? _dobDisplay : null,
                    isDark: isDark,
                    surfaceColor: surfaceColor,
                    borderColor: borderColor,
                    primaryTxt: primaryTxt,
                    secondTxt: secondTxt,
                    onTap: _openDobModal,
                  ),
                  const SizedBox(height: 20),

                  // ── Location ──────────────────────────────────
                  _sectionLabel('LOCATION'),
                  TextFormField(
                    controller: _villageTownController,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      hintText: 'Village / Town / Ward',
                      prefixIcon: Icon(Icons.location_city_outlined),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Village/town is required'
                        : null,
                  ),
                  const SizedBox(height: 14),
                  FutureBuilder<List<District>>(
                    future: _districtsFuture,
                    builder: (context, snapshot) {
                      final applyDataProvider = Provider.of<ApplyDataProvider>(context);
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      final errorMessage = applyDataProvider.districtsError;
                      if (snapshot.hasError || errorMessage != null) {
                        return LoadErrorRetryWidget(
                          message: errorMessage ?? 'Failed to load districts. Please try again.',
                          onRetry: _retryLoadDistricts,
                          compact: true,
                        );
                      }
                      final districts = snapshot.data ?? const <District>[];
                      if (districts.isEmpty) {
                        return const Text('No districts available');
                      }
                      final selectedDistrictValue = districts.any((d) => d.id == _districtId)
                          ? _districtId
                          : null;

                      return DropdownButtonFormField<String>(
                        initialValue: selectedDistrictValue,
                        decoration: const InputDecoration(
                          hintText: 'Select district',
                          prefixIcon: Icon(Icons.map_outlined),
                        ),
                        items: districts
                            .map(
                              (d) => DropdownMenuItem<String>(
                                value: d.id,
                                child: Text(
                                  d.districtName,
                                  style: TextStyle(
                                    color: primaryTxt,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (val) {
                          if (val != null) {
                            setState(() {
                              _districtId = val;
                              _districtName = districts.firstWhere((d) => d.id == val).districtName;
                            });
                          }
                        },
                        validator: (v) => (v == null || v.isEmpty) ? 'Please select district' : null,
                      );
                    },
                  ),
                  const SizedBox(height: 20),

                  // ── Contact ───────────────────────────────────
                  _sectionLabel('CONTACT'),
                  TextFormField(
                    controller: _phoneController,
                    keyboardType: TextInputType.phone,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(10),
                    ],
                    decoration: const InputDecoration(
                      hintText: '10-digit mobile number',
                      prefixIcon: Icon(Icons.phone_outlined),
                      counterText: '',
                    ),
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) {
                        return 'Phone number is required';
                      }
                      if (v.trim().length < 10) {
                        return 'Enter a valid 10-digit phone number';
                      }
                      return null;
                    },
                  ),
                ],
              ),
            ),
          ),
          // Fixed bottom button
          Container(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkBg : AppColors.lightBg,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.08),
                  blurRadius: 8,
                  offset: const Offset(0, -2),
                ),
              ],
            ),
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 54,
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _saveAndNext,
                  icon: const Icon(Icons.arrow_forward_rounded, size: 20),
                  label: const Text(
                    'Next: Case Type',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primaryBlue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    elevation: 3,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────
//  Gender Pill Selector
// ─────────────────────────────────────────────────────────
class _GenderPillSelector extends StatelessWidget {
  const _GenderPillSelector({
    required this.selected,
    required this.isDark,
    required this.options,
    required this.resolveIcon,
    required this.onChanged,
    this.locked = false,
  });

  final String selected;
  final bool isDark;
  final List<GenderOption> options;
  final IconData? Function(String) resolveIcon;
  final ValueChanged<String> onChanged;

  /// When true the selection cannot be changed (e.g. Women & Children
  /// eligibility forces the gender to Female).
  final bool locked;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: options.asMap().entries.map((entry) {
        final index = entry.key;
        final opt = entry.value;
        final isLast = index == options.length - 1;
        return Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: isLast ? 0 : 8),
            child: _GenderPill(
              option: opt,
              isActive: opt.value == selected,
              isDark: isDark,
              resolveIcon: resolveIcon,
              onTap: locked ? null : () => onChanged(opt.value),
            ),
          ),
        );
      }).toList(),
    );
  }
}

class _GenderPill extends StatelessWidget {
  const _GenderPill({
    required this.option,
    required this.isActive,
    required this.isDark,
    required this.resolveIcon,
    required this.onTap,
  });

  final GenderOption option;
  final bool isActive;
  final bool isDark;
  final IconData? Function(String) resolveIcon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final inactiveBorder = isDark
        ? AppColors.borderDark
        : AppColors.borderLight;
    final inactiveText = isDark
        ? AppColors.textSecondaryDark
        : AppColors.textSecondaryLight;
    final activeBg = isDark ? AppColors.darkSurface : Colors.white;

    final borderColor = isActive ? AppColors.primaryBlue : inactiveBorder;
    final foregroundColor = isActive ? AppColors.primaryBlue : inactiveText;

    final buttonStyle = OutlinedButton.styleFrom(
      foregroundColor: foregroundColor,
      backgroundColor: isActive
          ? AppColors.primaryBlue.withValues(alpha: 0.08)
          : activeBg,
      side: BorderSide(color: borderColor, width: isActive ? 2.0 : 1.0),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
    );

    final icon = option.iconName.isNotEmpty ? resolveIcon(option.iconName) : null;
    final label = Text(
      option.label,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13,
        fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
      ),
    );

    return SizedBox(
      width: double.infinity,
      child: icon != null
          ? OutlinedButton.icon(
              onPressed: onTap,
              icon: Icon(icon, size: 17),
              label: label,
              style: buttonStyle,
            )
          : OutlinedButton(onPressed: onTap, style: buttonStyle, child: label),
    );
  }
}

// ─────────────────────────────────────────────────────────
//  DOB Trigger Button
// ─────────────────────────────────────────────────────────
class _DobTriggerButton extends StatelessWidget {
  const _DobTriggerButton({
    required this.dobDisplay,
    required this.isDark,
    required this.surfaceColor,
    required this.borderColor,
    required this.primaryTxt,
    required this.secondTxt,
    required this.onTap,
  });

  final String? dobDisplay;
  final bool isDark;
  final Color surfaceColor;
  final Color borderColor;
  final Color primaryTxt;
  final Color secondTxt;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hasValue = dobDisplay != null;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: surfaceColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          children: [
            Icon(
              Icons.calendar_month_outlined,
              size: 20,
              color: hasValue
                  ? AppColors.primaryBlue
                  : (isDark ? AppColors.iconDark : AppColors.iconLight),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                hasValue ? dobDisplay! : 'Select date of birth',
                style: TextStyle(
                  fontSize: 14,
                  color: hasValue
                      ? primaryTxt
                      : (isDark ? AppColors.placeholderDark : AppColors.placeholderLight),
                  fontWeight: hasValue ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ),
            Icon(
              hasValue
                  ? Icons.edit_calendar_outlined
                  : Icons.chevron_right_rounded,
              size: 20,
              color: hasValue
                  ? AppColors.primaryBlue
                  : (isDark ? AppColors.iconDark : AppColors.iconLight),
            ),
          ],
        ),
      ),
    );
  }
}
