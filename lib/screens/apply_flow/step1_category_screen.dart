import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/localization/app_localizations.dart';
import '../../providers/apply_data_provider.dart';
import '../../models/legal_aid_category.dart';
import '../../providers/draft_provider.dart';
import '../../widgets/load_error_retry_widget.dart';

class Step1CategoryScreen extends StatefulWidget {
  final VoidCallback onNext;

  const Step1CategoryScreen({super.key, required this.onNext});

  @override
  State<Step1CategoryScreen> createState() => _Step1CategoryScreenState();
}

class _Step1CategoryScreenState extends State<Step1CategoryScreen> {
  late Future<List<LegalAidCategory>> _categoriesFuture;

  @override
  void initState() {
    super.initState();
    _categoriesFuture = Provider.of<ApplyDataProvider>(context, listen: false).getLegalAidCategories();
  }

  void _retryLoadCategories() {
    setState(() {
      _categoriesFuture = Provider.of<ApplyDataProvider>(
        context,
        listen: false,
      ).getLegalAidCategories();
    });
  }

  @override
  Widget build(BuildContext context) {
    final draftProvider = Provider.of<DraftProvider>(context);
    final applyDataProvider = Provider.of<ApplyDataProvider>(context);
    final selectedCatId = draftProvider.draft?.categoryId;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return FutureBuilder<List<LegalAidCategory>>(
      future: _categoriesFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        final errorMessage = applyDataProvider.categoriesError;
        if (snapshot.hasError || errorMessage != null) {
          return LoadErrorRetryWidget(
            message: errorMessage ?? 'Failed to load categories. Please try again.',
            onRetry: _retryLoadCategories,
          );
        }
        final list = snapshot.data ?? [];

        return Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      "${context.tr('step_progress', args: {'current': '1', 'total': '5'})}: ${context.tr('step_category')}",
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    context.tr('step_1_sub', fallback: "Select the category under which you or the applicant qualify for free legal services."),
                    style: const TextStyle(fontSize: 13, color: AppColors.textSecondaryLight),
                  ),
                  const SizedBox(height: 20),

                  ...list.map((cat) {
                    final isSelected = selectedCatId == cat.id;
                    final catIcon = Provider.of<ApplyDataProvider>(context, listen: false).resolveIcon(cat.iconUrl ?? cat.iconName);

                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? (isDark ? AppColors.primaryBlue.withValues(alpha: 0.2) : const Color(0xFFEFF6FF))
                            : (isDark ? AppColors.darkSurface : Colors.white),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isSelected ? AppColors.primaryBlue : (isDark ? AppColors.borderDark : AppColors.borderLight),
                          width: isSelected ? 2 : 1,
                        ),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () {
                          draftProvider.updateCategory(cat.id, cat.categoryCode, cat.categoryName);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? AppColors.primaryBlue
                                      : (isDark ? Colors.grey.shade800 : Colors.grey.shade100),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  catIcon,
                                  color: isSelected ? Colors.white : (isDark ? AppColors.textSecondaryDark : AppColors.textSecondaryLight),
                                  size: 24,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      cat.categoryName,
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 15,
                                        color: isSelected ? AppColors.primaryBlue : null,
                                      ),
                                    ),
                                    if (cat.description != null && cat.description!.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        cat.description!,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: isDark ? AppColors.textSecondaryDark : AppColors.textSecondaryLight,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (isSelected)
                                const Padding(
                                  padding: EdgeInsets.only(left: 8),
                                  child: Icon(Icons.check_circle, color: AppColors.primaryBlue, size: 20),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                ],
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
                  height: 52,
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: selectedCatId == null ? null : widget.onNext,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primaryBlue,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        context.tr('next_applicant_details', fallback: "Next: Applicant Details →"),
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.white),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
