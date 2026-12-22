import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/chamado.dart';
import '../models/custo_tecnico_equipe.dart';
import '../services/custos_equipe_service.dart';

/// Modal para o técnico alocado (auxiliar ou co-participante) informar seus próprios
/// gastos no chamado (KM, pedágio, refeição, hospedagem, outros) ou confirmar carona/sem gastos.
class CustoTecnicoAuxiliarDialog extends StatefulWidget {
  final Chamado chamado;
  final String tecnicoId;
  final String tecnicoNome;

  const CustoTecnicoAuxiliarDialog({
    super.key,
    required this.chamado,
    required this.tecnicoId,
    required this.tecnicoNome,
  });

  @override
  State<CustoTecnicoAuxiliarDialog> createState() => _CustoTecnicoAuxiliarDialogState();
}

class _CustoTecnicoAuxiliarDialogState extends State<CustoTecnicoAuxiliarDialog> {
  final _currencyFormat = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
  bool _carregando = true;
  bool _salvando = false;
  bool _semGastos = false;

  final _kmCtrl = TextEditingController(text: '0.0');
  final _pedagioCtrl = TextEditingController(text: '0.00');
  final _refeicaoCtrl = TextEditingController(text: '0.00');
  final _hospedagemCtrl = TextEditingController(text: '0.00');
  final _outrosCtrl = TextEditingController(text: '0.00');
  final _obsCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    for (final c in [_kmCtrl, _pedagioCtrl, _refeicaoCtrl, _hospedagemCtrl, _outrosCtrl]) {
      c.addListener(() {
        if (mounted) setState(() {});
      });
    }
    _carregarExistente();
  }

  @override
  void dispose() {
    _kmCtrl.dispose();
    _pedagioCtrl.dispose();
    _refeicaoCtrl.dispose();
    _hospedagemCtrl.dispose();
    _outrosCtrl.dispose();
    _obsCtrl.dispose();
    super.dispose();
  }

  double _parse(String raw) =>
      double.tryParse(raw.trim().replaceAll(',', '.')) ?? 0.0;

  Future<void> _carregarExistente() async {
    final lista = await CustosEquipeService.instance.carregarPorChamado(widget.chamado.id);
    for (final item in lista) {
      if (item.tecnicoId == widget.tecnicoId) {
        _semGastos = item.semGastos;
        _kmCtrl.text = item.kmRodado.toStringAsFixed(1);
        _pedagioCtrl.text = item.pedagio.toStringAsFixed(2);
        _refeicaoCtrl.text = item.refeicao.toStringAsFixed(2);
        _hospedagemCtrl.text = item.hospedagem.toStringAsFixed(2);
        _outrosCtrl.text = item.outrosCustos.toStringAsFixed(2);
        _obsCtrl.text = item.observacoes ?? '';
        break;
      }
    }
    if (mounted) setState(() => _carregando = false);
  }

  Future<void> _salvar() async {
    setState(() => _salvando = true);
    try {
      final reg = CustoTecnicoEquipe(
        chamadoId: widget.chamado.id,
        tecnicoId: widget.tecnicoId,
        tecnicoNome: widget.tecnicoNome,
        kmRodado: _semGastos ? 0.0 : _parse(_kmCtrl.text),
        pedagio: _semGastos ? 0.0 : _parse(_pedagioCtrl.text),
        refeicao: _semGastos ? 0.0 : _parse(_refeicaoCtrl.text),
        hospedagem: _semGastos ? 0.0 : _parse(_hospedagemCtrl.text),
        outrosCustos: _semGastos ? 0.0 : _parse(_outrosCtrl.text),
        semGastos: _semGastos,
        confirmado: true,
        observacoes: _obsCtrl.text.trim().isEmpty ? null : _obsCtrl.text.trim(),
      );
      await CustosEquipeService.instance.salvarCustoTecnico(reg);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Seus gastos foram registrados e sincronizados com sua planilha!'),
          backgroundColor: Color(0xFF10B981),
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[CustoTecnicoAuxiliarDialog] Erro ao salvar: $e');
      }
      if (mounted) {
        setState(() => _salvando = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Não foi possível salvar seus gastos. Tente novamente.'),
            backgroundColor: Color(0xFFDC2626),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalPreview = _semGastos
        ? 0.0
        : (_parse(_kmCtrl.text) * widget.chamado.taxaKm) +
            _parse(_pedagioCtrl.text) +
            _parse(_refeicaoCtrl.text) +
            _parse(_hospedagemCtrl.text) +
            _parse(_outrosCtrl.text);

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Row(
        children: [
          const Icon(Icons.receipt_long_outlined, color: Color(0xFF0A369D)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Meus Gastos • ATS-${widget.chamado.numeroAts}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                Text(
                  widget.chamado.razaoSocial,
                  style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: _carregando
            ? const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CheckboxListTile(
                      value: _semGastos,
                      onChanged: (v) => setState(() => _semGastos = v ?? false),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      activeColor: const Color(0xFF10B981),
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text(
                        'Não tive gastos próprios (fui de carona / sem despesas)',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (!_semGastos) ...[
                      const SizedBox(height: 8),
                      TextField(
                        controller: _kmCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: 'KM Rodado próprio (km)',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _pedagioCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              decoration: InputDecoration(
                                labelText: 'Pedágio (R\$)',
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: _refeicaoCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              decoration: InputDecoration(
                                labelText: 'Refeição (R\$)',
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _hospedagemCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              decoration: InputDecoration(
                                labelText: 'Hospedagem (R\$)',
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: _outrosCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              decoration: InputDecoration(
                                labelText: 'Outros (R\$)',
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _obsCtrl,
                        maxLines: 2,
                        decoration: InputDecoration(
                          labelText: 'Observações (opcional)',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                          isDense: true,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Total dos seus gastos:',
                            style: TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
                          ),
                          Text(
                            _currencyFormat.format(totalPreview),
                            style: const TextStyle(color: Color(0xFF34D399), fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _salvando ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        ElevatedButton.icon(
          onPressed: (_carregando || _salvando) ? null : _salvar,
          icon: const Icon(Icons.check_circle_outline, size: 17),
          label: Text(_salvando ? 'Salvando...' : 'Confirmar Meus Gastos'),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF10B981),
            foregroundColor: Colors.white,
          ),
        ),
      ],
    );
  }
}
