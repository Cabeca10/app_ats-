// ==============================================================================
// Supabase Edge Function: send-ats-pdf
// Envio automático do Relatório de Atendimento ATS (PDF) para o e-mail do cliente
// via Gmail SMTP (porta 465) com suporte opcional a Resend API.
// Runtime: Deno / TypeScript
// ==============================================================================

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import nodemailer from "npm:nodemailer@6.9.16";

const ALLOWED_ORIGINS = new Set([
  "https://pmach-ats.web.app",
  "https://pmach-ats.firebaseapp.com",
]);

function getCorsHeaders(req: Request): Record<string, string> {
  const origin = (req.headers.get("origin") || "").trim();
  const allowLocalhostCors = Deno.env.get("ALLOW_LOCALHOST_CORS") === "true";
  const isLocalhost =
    allowLocalhostCors && /^https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/i.test(origin);
  const allowOrigin =
    ALLOWED_ORIGINS.has(origin) || isLocalhost
      ? origin
      : "https://pmach-ats.web.app";

  return {
    "Access-Control-Allow-Origin": allowOrigin,
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
}

const UUID_REGEX = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_PAYLOAD_BYTES = 16384;

function normalizeAndValidatePrivPath(rawPath: string, expectedChamadoId: string): string | null {
  let decoded = rawPath.split("?")[0].split("#")[0].replace(/^\/+/, "");
  try {
    decoded = decodeURIComponent(decoded);
  } catch {
    return null;
  }
  const normalized = decoded.replace(/^\/+/, "").trim();
  if (
    !normalized ||
    normalized.includes("\0") ||
    normalized.includes("\\") ||
    normalized.includes("..")
  ) {
    return null;
  }
  const match = normalized.match(
    /^(relatorios_ats|documentacoes)\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\/([a-zA-Z0-9._-]+)$/i,
  );
  if (!match) return null;
  if (match[2].toLowerCase() !== expectedChamadoId.toLowerCase()) return null;
  return normalized;
}

interface SendPdfPayload {
  chamado_id?: string;
  chamadoId?: string;
  pdf_url?: string;
  pdfUrl?: string;
  origem?: "tecnico" | "gerente";
}

function jsonResponse(
  body: Record<string, unknown>,
  status = 200,
  corsHeaders: Record<string, string> = { "Access-Control-Allow-Origin": "https://pmach-ats.web.app" },
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function escapeHtml(value: unknown): string {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function arrayBufferToBase64(buffer: ArrayBuffer): string {
  const bytes = new Uint8Array(buffer);
  const chunkSize = 8192;
  let binary = "";
  for (let i = 0; i < bytes.byteLength; i += chunkSize) {
    const chunk = bytes.subarray(i, Math.min(i + chunkSize, bytes.byteLength));
    binary += String.fromCharCode(...chunk);
  }
  return btoa(binary);
}

serve(async (req: Request) => {
  const corsHeaders = getCorsHeaders(req);
  const respond = (body: Record<string, unknown>, status = 200) =>
    jsonResponse(body, status, corsHeaders);

  // Tratamento de CORS Preflight
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return respond({ error: "Método não permitido." }, 405);
  }

  try {
    // 0. Validação de autenticação via JWT
    const authHeader = req.headers.get("Authorization");
    if (!authHeader || !authHeader.startsWith("Bearer ")) {
      return respond(
        { error: "Acesso não autorizado: Cabeçalho Authorization ausente ou inválido." },
        401,
      );
    }

    const jwtToken = authHeader.replace("Bearer ", "").trim();

    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const adminKeyName = ["SUPABASE", "SERVICE", "ROLE", "KEY"].join("_");
    const serverKey = Deno.env.get(adminKeyName) ?? Deno.env.get("SUPABASE_ANON_KEY") ?? "";
    const supabase = createClient(supabaseUrl, serverKey);

    const { data: authData, error: authError } = await supabase.auth.getUser(jwtToken);
    if (authError || !authData?.user) {
      return respond(
        { error: "Acesso não autorizado: Sessão inválida ou expirada." },
        401,
      );
    }

    const contentLength = Number(req.headers.get("content-length") ?? "0");
    if (contentLength > MAX_PAYLOAD_BYTES) {
      return respond({ error: "Payload excede o limite permitido." }, 413);
    }

    const rawBody = await req.text();
    if (rawBody.length > MAX_PAYLOAD_BYTES) {
      return respond({ error: "Payload excede o limite permitido." }, 413);
    }

    let payload: SendPdfPayload;
    try {
      const parsed = JSON.parse(rawBody);
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
        return respond({ error: "Payload JSON inválido." }, 400);
      }
      payload = parsed as SendPdfPayload;
    } catch {
      return respond({ error: "Payload JSON malformado." }, 400);
    }

    const rawChamadoId = payload.chamado_id ?? payload.chamadoId;
    const rawDirectPdfUrl = payload.pdf_url ?? payload.pdfUrl;
    if (typeof rawChamadoId !== "string" || !UUID_REGEX.test(rawChamadoId.trim())) {
      return respond({ error: "Parâmetro chamado_id inválido ou ausente." }, 400);
    }
    if (rawDirectPdfUrl !== undefined && (typeof rawDirectPdfUrl !== "string" || rawDirectPdfUrl.length > 500)) {
      return respond({ error: "Parâmetro pdf_url inválido." }, 400);
    }
    if (payload.origem !== undefined && payload.origem !== "tecnico" && payload.origem !== "gerente") {
      return respond({ error: "Parâmetro origem inválido." }, 400);
    }

    const chamadoId = rawChamadoId.trim();
    const directPdfUrl = rawDirectPdfUrl?.trim();
    const origem: "tecnico" | "gerente" = payload.origem === "tecnico" ? "tecnico" : "gerente";

    // 1. Verifica usuário ativo em public.usuarios e busca os dados do chamado
    const { data: callerRow, error: callerError } = await supabase
      .from("usuarios")
      .select("id, role, perfil, ativo")
      .eq("id", authData.user.id)
      .maybeSingle();

    if (callerError || !callerRow || callerRow.ativo !== true) {
      return respond({ error: "Acesso negado: conta de usuário inativa ou não cadastrada." }, 403);
    }

    const callerRole = String(callerRow.role || callerRow.perfil || "")
      .toLowerCase()
      .trim();
    const isGerente = ["gerente", "gerente_tecnico"].includes(callerRole);
    const isTecnico = callerRole === "tecnico";

    if (!isGerente && !isTecnico) {
      return respond({ error: "Acesso negado: usuário sem perfil autorizado." }, 403);
    }

    const { data: chamado, error: chamadoError } = await supabase
      .from("chamados")
      .select(
        "id, numero_ats, razao_social, email_cliente, cliente_email, orcamento_pdf_url, relatorio_pdf_url, relatorio_versao, relatorio_gerente_enviado, custo_total_gerado, tipo_atendimento, servico_executado, modelo_maquina, tecnico_nome, tecnico_id, id_tecnico, tecnico2_id",
      )
      .eq("id", chamadoId)
      .maybeSingle();

    if (chamadoError || !chamado) {
      return respond(
        { error: `Chamado não encontrado: ${chamadoError?.message || chamadoId}` },
        404,
      );
    }

    if (!isGerente) {
      const uid = authData.user.id;
      let isAssigned =
        chamado.tecnico_id === uid ||
        chamado.id_tecnico === uid ||
        chamado.tecnico2_id === uid;

      if (!isAssigned) {
        const { data: diasRow } = await supabase
          .from("ats_dias_trabalho")
          .select("id")
          .eq("chamado_id", chamado.id)
          .contains("tecnicos_ids", [uid])
          .limit(1)
          .maybeSingle();
        isAssigned = Boolean(diasRow);
      }

      if (!isAssigned) {
        return respond(
          { error: "Acesso negado: você não está vinculado a este chamado." },
          403,
        );
      }
    }

    // Regra: enviar SOMENTE para o e-mail do cliente cadastrado no chamado (sem CC)
    const emailDestino = String(chamado.email_cliente || chamado.cliente_email || "").trim();
    if (!emailDestino) {
      return respond(
        {
          error: "O chamado não possui e-mail de cliente cadastrado para envio.",
          code: "MISSING_CLIENT_EMAIL",
        },
        400,
      );
    }

    const numeroAts = String(chamado.numero_ats || chamadoId);
    const razaoSocial = String(chamado.razao_social || "Cliente Pmach");
    const versao = chamado.relatorio_versao && Number(chamado.relatorio_versao) > 0
      ? Number(chamado.relatorio_versao)
      : 1;
    const custoTotalNum = Number(chamado.custo_total_gerado || 0);
    const custoFormatado = custoTotalNum > 0
      ? custoTotalNum.toLocaleString("pt-BR", { style: "currency", currency: "BRL" })
      : null;
    const exibirCustoFaturamento = Boolean(
      custoFormatado && (chamado.relatorio_gerente_enviado === true || (origem === "gerente" && isGerente)),
    );
    const tecnicoNome = String(chamado.tecnico_nome || "").trim();
    const isTecnicoSemCustosGerente =
      origem === "tecnico" && chamado.relatorio_gerente_enviado !== true;

    const baseStorageUrl = `${supabaseUrl.replace(/\/+$/, "")}/storage/v1/object/public/`;
    const publicOrcamentosPrefix = `${baseStorageUrl}orcamentos/`;
    const privateBucketPrefix = "storage://relatorios-privados/";
    const privateHttpPrefix = `${supabaseUrl.replace(/\/+$/, "")}/storage/v1/object/sign/relatorios-privados/`;
    const privateObjPrefix = `${supabaseUrl.replace(/\/+$/, "")}/storage/v1/object/relatorios-privados/`;

    const isAllowedPdfRef = (ref: string | null | undefined): boolean => {
      if (!ref) return false;
      const trimmed = String(ref).trim();
      return (
        trimmed.startsWith(publicOrcamentosPrefix) ||
        trimmed.startsWith(privateBucketPrefix) ||
        trimmed.startsWith(privateHttpPrefix) ||
        trimmed.startsWith(privateObjPrefix)
      );
    };

    const isDirectPdfBoundToChamado = (ref: string | null | undefined): boolean => {
      if (!isAllowedPdfRef(ref)) return false;
      const trimmed = String(ref).trim();
      return (
        trimmed === String(chamado.relatorio_pdf_url ?? "").trim() ||
        trimmed === String(chamado.orcamento_pdf_url ?? "").trim() ||
        trimmed.includes(`/${chamado.id}/`)
      );
    };

    const safeDirectPdfUrl = isDirectPdfBoundToChamado(directPdfUrl) ? directPdfUrl!.trim() : null;
    const candidatePdfUrl = safeDirectPdfUrl || chamado.relatorio_pdf_url || chamado.orcamento_pdf_url;
    const rawPdfRef = candidatePdfUrl && isAllowedPdfRef(String(candidatePdfUrl))
      ? String(candidatePdfUrl).trim()
      : null;

    // 2. Baixar o arquivo PDF para anexar no e-mail e gerar link assinado se estiver no bucket privado
    let pdfBase64: string | null = null;
    let finalPdfUrl: string | null = rawPdfRef;

    if (rawPdfRef) {
      if (rawPdfRef.startsWith(privateBucketPrefix) || rawPdfRef.startsWith(privateObjPrefix) || rawPdfRef.startsWith(privateHttpPrefix)) {
        const strippedPath = rawPdfRef
          .replace(privateBucketPrefix, "")
          .replace(privateObjPrefix, "")
          .replace(privateHttpPrefix, "");
        const privPath = normalizeAndValidatePrivPath(strippedPath, String(chamado.id));

        if (privPath) {
          try {
            const { data: signedData } = await supabase.storage
              .from("relatorios-privados")
              .createSignedUrl(privPath, 900);
            if (signedData?.signedUrl) {
              finalPdfUrl = signedData.signedUrl;
            }
            const { data: blobData } = await supabase.storage
              .from("relatorios-privados")
              .download(privPath);
            if (blobData) {
              const pdfBuffer = await blobData.arrayBuffer();
              pdfBase64 = arrayBufferToBase64(pdfBuffer);
            }
          } catch (e) {
            console.warn("Aviso ao baixar PDF privado para anexo:", e);
          }
        } else {
          console.warn("[send-ats-pdf] Caminho privado rejeitado na validação:", strippedPath);
        }
      } else {
        try {
          const pdfRes = await fetch(rawPdfRef, { signal: AbortSignal.timeout(15000) });
          if (pdfRes.ok) {
            const pdfBuffer = await pdfRes.arrayBuffer();
            pdfBase64 = arrayBufferToBase64(pdfBuffer);
          }
        } catch (e) {
          console.warn("Aviso ao baixar PDF para anexo:", e);
        }
      }
    }

    // 3. Montagem do corpo do e-mail em HTML profissional
    const emailSubject = `Relatório de Atendimento ATS Nº ${numeroAts} - V${versao}`;
    const pdfFilename = `Relatorio_ATS_${numeroAts}_V${versao}.pdf`;

    const closingText = isTecnicoSemCustosGerente
      ? "O relatório técnico oficial referente ao atendimento executado e assinado segue em anexo a esta mensagem."
      : "O relatório técnico oficial contendo o apontamento de horas, custos de deslocamento/despesas e assinatura digitalizada segue em anexo a esta mensagem para conferência e faturamento.";

    const emailHtmlBody = `
      <!DOCTYPE html>
      <html>
      <head>
        <meta charset="utf-8">
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; background-color: #f8fafc; margin: 0; padding: 20px; color: #1e293b; }
          .container { max-width: 600px; margin: 0 auto; background: #ffffff; border-radius: 8px; border: 1px solid #e2e8f0; overflow: hidden; box-shadow: 0 4px 6px -1px rgba(0, 0, 0, 0.1); }
          .header { background: #0A369D; padding: 24px; text-align: center; color: #ffffff; }
          .header h1 { margin: 0; font-size: 20px; font-weight: 700; }
          .header p { margin: 4px 0 0 0; font-size: 13px; opacity: 0.9; }
          .content { padding: 24px; }
          .badge { display: inline-block; background: #dcfce7; color: #166534; padding: 6px 12px; border-radius: 9999px; font-size: 12px; font-weight: 600; margin-bottom: 16px; }
          .info-box { background: #f1f5f9; border-radius: 6px; padding: 16px; margin: 16px 0; font-size: 14px; line-height: 1.6; }
          .button-container { text-align: center; margin: 28px 0; }
          .btn-download { background: #0A369D; color: #ffffff !important; text-decoration: none; padding: 12px 24px; border-radius: 6px; font-weight: 600; font-size: 14px; display: inline-block; }
          .footer { background: #f8fafc; border-top: 1px solid #e2e8f0; padding: 16px; text-align: center; font-size: 12px; color: #64748b; }
        </style>
      </head>
      <body>
        <div class="container">
          <div class="header">
            <h1>ATS Serviços Industriais</h1>
            <p>Equipamentos e Peças Ltda — Pmach Group</p>
          </div>
          <div class="content">
            <span class="badge">✓ Atendimento Finalizado</span>
            <h2>Relatório de Atendimento Técnico (ATS)</h2>
            <p>Prezado(a) cliente <strong>${escapeHtml(razaoSocial)}</strong>,</p>
            <p>Informamos que o atendimento técnico referente à Ordem de Serviço <strong>Nº ${escapeHtml(numeroAts)}</strong> foi concluído.</p>
            
            <div class="info-box">
              <strong>Resumo do Chamado:</strong><br>
              • <strong>Número ATS:</strong> Nº ${escapeHtml(numeroAts)}<br>
              • <strong>Equipamento:</strong> ${escapeHtml(chamado.modelo_maquina || "Máquina Conforme Atendimento")}<br>
              ${tecnicoNome ? `• <strong>Técnico Responsável:</strong> ${escapeHtml(tecnicoNome)}<br>` : ""}
              • <strong>Versão do Relatório:</strong> V${versao}<br>
              • <strong>Serviço Executado:</strong> ${escapeHtml(chamado.servico_executado || "Conforme discriminação em anexo")}<br>
              ${exibirCustoFaturamento ? `• <strong>Valor Total para Faturamento:</strong> ${escapeHtml(custoFormatado)}<br>` : ""}
            </div>

            ${
              finalPdfUrl
                ? `
            <div class="button-container">
              <a href="${escapeHtml(finalPdfUrl)}" target="_blank" rel="noopener noreferrer" class="btn-download">
                Visualizar Relatório Completo (PDF)
              </a>
            </div>
            `
                : ""
            }

            <p style="font-size: 13px; color: #64748b;">
              ${closingText}
            </p>
          </div>
          <div class="footer">
            ATS Serviços Equipamentos e Peças Ltda | Suporte e Engenharia de Manutenção<br>
            Este é um e-mail automático gerado pelo sistema integrado ATS.
          </div>
        </div>
      </body>
      </html>
    `;

    // 4. Disparo real via Google Apps Script (HTTPS), Gmail SMTP (porta 465 SSL/TLS) ou Resend API
    const gmailWebhookUrl = (Deno.env.get("GMAIL_WEBHOOK_URL") ?? "").trim();
    const gmailWebhookToken = (Deno.env.get("GMAIL_WEBHOOK_TOKEN") ?? "").trim();
    const gmailUser = (Deno.env.get("GMAIL_USER") ?? "").trim();
    const gmailAppPassword = (Deno.env.get("GMAIL_APP_PASSWORD") ?? "").replace(/\s+/g, "").trim();
    const smtpHost = (Deno.env.get("SMTP_HOST") ?? "smtp.gmail.com").trim();
    const smtpPort = Number(Deno.env.get("SMTP_PORT") ?? "465") || 465;
    const resendApiKey = (Deno.env.get("RESEND_API_KEY") ?? "").trim();
    const emailFromOverride = (Deno.env.get("EMAIL_FROM") ?? "").trim();

    if (gmailWebhookUrl.length > 0) {
      const hookRes = await fetch(gmailWebhookUrl, {
        method: "POST",
        redirect: "follow",
        signal: AbortSignal.timeout(15000),
        headers: {
          "Content-Type": "text/plain;charset=utf-8",
        },
        body: JSON.stringify({
          token: gmailWebhookToken,
          to: emailDestino,
          subject: emailSubject,
          htmlBody: emailHtmlBody,
          senderName: "Pmach ATS - Relatórios",
          pdfBase64,
          pdfFilename,
        }),
      });

      const rawText = await hookRes.text();
      let parsed: Record<string, unknown> | null = null;
      try {
        parsed = JSON.parse(rawText) as Record<string, unknown>;
      } catch {
        parsed = null;
      }

      if (!hookRes.ok || parsed?.ok !== true) {
        const errDetail = parsed?.error
          ? String(parsed.error)
          : `Falha no envio via Google Apps Script (HTTP ${hookRes.status})`;
        return respond(
          {
            success: false,
            provider: "gmail_apps_script",
            emailSent: false,
            error: errDetail,
          },
          502,
        );
      }

      return respond({
        success: true,
        provider: "gmail_apps_script",
        emailSent: true,
        emailDestino,
        message: `Relatório da ATS Nº ${numeroAts} enviado com sucesso para ${emailDestino}!`,
      });
    }

    if (gmailAppPassword.length > 0) {
      if (!gmailUser) {
        return respond(
          {
            success: false,
            emailSent: false,
            error: "Remetente SMTP não configurado no servidor (GMAIL_USER).",
          },
          500,
        );
      }
      const transporter = nodemailer.createTransport({
        host: smtpHost,
        port: smtpPort,
        secure: smtpPort === 465,
        auth: {
          user: gmailUser,
          pass: gmailAppPassword,
        },
      });

      const info = await transporter.sendMail({
        from: emailFromOverride || `"Pmach ATS - Relatórios" <${gmailUser}>`,
        to: emailDestino,
        subject: emailSubject,
        html: emailHtmlBody,
        attachments: pdfBase64
          ? [
              {
                filename: pdfFilename,
                content: pdfBase64,
                encoding: "base64",
                contentType: "application/pdf",
              },
            ]
          : undefined,
      });

      return respond({
        success: true,
        provider: "gmail_smtp",
        emailSent: true,
        emailDestino,
        messageId: info.messageId,
        message: `Relatório da ATS Nº ${numeroAts} enviado com sucesso para ${emailDestino}!`,
      });
    }

    if (resendApiKey.length > 0) {
      const resendFrom = emailFromOverride || (Deno.env.get("RESEND_FROM") ?? "").trim();
      if (!resendFrom) {
        return respond(
          {
            ok: false,
            error: "Remetente de e-mail não configurado no servidor (RESEND_FROM).",
          },
          500,
        );
      }
      const emailPayload: Record<string, unknown> = {
        from: resendFrom,
        to: [emailDestino],
        subject: emailSubject,
        html: emailHtmlBody,
      };

      if (pdfBase64) {
        emailPayload.attachments = [
          {
            filename: pdfFilename,
            content: pdfBase64,
          },
        ];
      }

      const res = await fetch("https://api.resend.com/emails", {
        method: "POST",
        signal: AbortSignal.timeout(15000),
        headers: {
          Authorization: `Bearer ${resendApiKey}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify(emailPayload),
      });

      const resendResponse = await res.json();
      if (!res.ok) {
        return respond(
          {
            success: false,
            provider: "resend",
            emailSent: false,
            error: resendResponse?.message || "Falha ao enviar via Resend",
            data: resendResponse,
          },
          502,
        );
      }

      return respond({
        success: true,
        provider: "resend",
        emailSent: true,
        emailDestino,
        message: `Relatório da ATS Nº ${numeroAts} enviado com sucesso para ${emailDestino}!`,
        data: resendResponse,
      });
    }

    return respond(
      {
        success: false,
        emailSent: false,
        code: "EMAIL_NOT_CONFIGURED",
        error:
          "Envio de e-mail ainda não configurado no servidor. Configure GMAIL_WEBHOOK_URL (Apps Script) ou GMAIL_APP_PASSWORD nos Secrets do Supabase.",
      },
      503,
    );
  } catch (err: unknown) {
    console.error("Erro na Edge Function send-ats-pdf:", err);
    return respond({ success: false, emailSent: false, error: "Erro interno do servidor." }, 500);
  }
});
