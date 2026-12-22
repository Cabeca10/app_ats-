import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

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
    "Access-Control-Allow-Headers":
      "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
}

const MAX_PAYLOAD_BYTES = 8192;
const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_REQUESTS = 5;
const ipRateLimitMap = new Map<string, number[]>();

function getClientIp(req: Request): string {
  const cfIp = req.headers.get("cf-connecting-ip");
  if (cfIp && cfIp.trim()) return cfIp.trim();
  const xff = req.headers.get("x-forwarded-for");
  if (xff && xff.trim()) return xff.split(",")[0].trim();
  const realIp = req.headers.get("x-real-ip");
  if (realIp && realIp.trim()) return realIp.trim();
  return "unknown";
}

function isRateLimited(ip: string): boolean {
  const now = Date.now();
  const timestamps = (ipRateLimitMap.get(ip) ?? []).filter(
    (ts) => now - ts < RATE_LIMIT_WINDOW_MS,
  );
  if (timestamps.length >= RATE_LIMIT_MAX_REQUESTS) {
    ipRateLimitMap.set(ip, timestamps);
    return true;
  }
  timestamps.push(now);
  ipRateLimitMap.set(ip, timestamps);
  return false;
}

async function verifyCaptchaIfConfigured(
  captchaToken: string,
  remoteIp: string,
): Promise<{ ok: boolean; error?: string }> {
  const turnstileSecret = (Deno.env.get("TURNSTILE_SECRET_KEY") ?? "").trim();
  const hcaptchaSecret = (Deno.env.get("HCAPTCHA_SECRET_KEY") ?? "").trim();

  if (!turnstileSecret && !hcaptchaSecret) {
    return { ok: true };
  }

  if (!captchaToken) {
    return { ok: false, error: "Verificacao CAPTCHA obrigatoria." };
  }

  const verifyUrl = turnstileSecret
    ? "https://challenges.cloudflare.com/turnstile/v0/siteverify"
    : "https://api.hcaptcha.com/siteverify";
  const secret = turnstileSecret || hcaptchaSecret;

  const form = new URLSearchParams({ secret, response: captchaToken });
  if (remoteIp !== "unknown") {
    form.set("remoteip", remoteIp);
  }

  const res = await fetch(verifyUrl, {
    method: "POST",
    body: form,
    signal: AbortSignal.timeout(8000),
  });
  if (!res.ok) {
    return { ok: false, error: "Falha ao validar CAPTCHA." };
  }
  const data = (await res.json()) as { success?: boolean };
  if (data.success !== true) {
    return { ok: false, error: "Token CAPTCHA invalido." };
  }
  return { ok: true };
}

function escapeHtml(str: string): string {
  return String(str)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function isValidEmail(email: string): boolean {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email);
}

serve(async (req) => {
  const corsHeaders = getCorsHeaders(req);

  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return new Response(
      JSON.stringify({ error: "Metodo nao permitido." }),
      {
        status: 405,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  }

  let claimedByThisRequest = false;
  let adminClient: ReturnType<typeof createClient> | null = null;
  let claimedToken = "";

  try {
    const clientIp = getClientIp(req);
    if (isRateLimited(clientIp)) {
      return new Response(
        JSON.stringify({ error: "Muitas requisicoes. Tente novamente em instantes." }),
        {
          status: 429,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const contentLength = Number(req.headers.get("content-length") ?? "0");
    if (contentLength > MAX_PAYLOAD_BYTES) {
      return new Response(
        JSON.stringify({ error: "Payload excede o limite permitido." }),
        {
          status: 413,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const rawBody = await req.text();
    if (rawBody.length > MAX_PAYLOAD_BYTES) {
      return new Response(
        JSON.stringify({ error: "Payload excede o limite permitido." }),
        {
          status: 413,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    let body: Record<string, unknown> | null = null;
    try {
      const parsed = JSON.parse(rawBody);
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        body = parsed as Record<string, unknown>;
      }
    } catch {
      body = null;
    }

    const token = String(body?.token ?? "").trim().toLowerCase();
    const captchaToken = String(
      body?.captchaToken ?? body?.cf_turnstile_response ?? "",
    ).trim();

    if (
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(
        token,
      )
    ) {
      return new Response(
        JSON.stringify({ error: "Token de orcamento invalido." }),
        {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const captchaCheck = await verifyCaptchaIfConfigured(captchaToken, clientIp);
    if (!captchaCheck.ok) {
      return new Response(
        JSON.stringify({ error: captchaCheck.error ?? "Acesso negado." }),
        {
          status: 403,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const supabaseUrl = (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/+$/, "");
    const envKeyName = ["SUPABASE", "SERVICE", "ROLE", "KEY"].join("_");
    const serviceKey = Deno.env.get(envKeyName) ?? "";
    const resendApiKey = (Deno.env.get("RESEND_API_KEY") ?? "").trim();
    const resendFrom = (Deno.env.get("RESEND_FROM") ?? "").trim();

    if (!supabaseUrl || !serviceKey) {
      return new Response(
        JSON.stringify({ error: "Configuracao interna do Supabase ausente." }),
        {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    if (!resendApiKey) {
      return new Response(
        JSON.stringify({
          error: "Servico de e-mail nao configurado no servidor (RESEND_API_KEY).",
        }),
        {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    if (!resendFrom) {
      return new Response(
        JSON.stringify({
          error: "Remetente de e-mail nao configurado no servidor (RESEND_FROM).",
        }),
        {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    adminClient = createClient(supabaseUrl, serviceKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { data: chamado, error: fetchError } = await adminClient
      .from("chamados")
      .select(
        "id, numero_ats, status, aceite_data, termos_aceitos, razao_social, cliente_razao_social, responsavel_aceite_nome, email_cliente, cliente_email, orcamento_pdf_url, pdf_url, comprovante_enviado_em",
      )
      .eq("token_url", token)
      .maybeSingle();

    if (fetchError) {
      throw new Error(`Falha ao consultar chamado: ${fetchError.message}`);
    }

    if (!chamado) {
      return new Response(
        JSON.stringify({ error: "Orcamento nao encontrado." }),
        {
          status: 404,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    if (chamado.status !== "aprovado_pendente" || chamado.termos_aceitos !== true) {
      return new Response(
        JSON.stringify({
          error: "Orcamento nao esta em estado aprovado para envio de comprovante.",
        }),
        {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    if (chamado.comprovante_enviado_em) {
      return new Response(
        JSON.stringify({
          error: "Comprovante de e-mail ja foi enviado para este orcamento.",
        }),
        {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const aceiteDateMs = chamado.aceite_data
      ? Date.parse(String(chamado.aceite_data))
      : NaN;
    const nowMs = Date.now();
    const maxWindowMs = 15 * 60 * 1000;

    if (
      Number.isNaN(aceiteDateMs) ||
      nowMs - aceiteDateMs > maxWindowMs ||
      aceiteDateMs - nowMs > 60 * 1000
    ) {
      return new Response(
        JSON.stringify({
          error:
            "Janela de envio automatico expirada para esta aprovacao.",
        }),
        {
          status: 403,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const pdfUrl = String(
      chamado.orcamento_pdf_url || chamado.pdf_url || "",
    ).trim();
    const expectedStoragePrefix = `${supabaseUrl}/storage/v1/object/public/orcamentos/`;

    if (!pdfUrl || !pdfUrl.startsWith(expectedStoragePrefix)) {
      return new Response(
        JSON.stringify({
          error: "URL do PDF da proposta invalida ou fora do Storage do projeto.",
        }),
        {
          status: 422,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const rawClientEmail = String(
      chamado.email_cliente || chamado.cliente_email || "",
    ).trim();
    const rawManagerEmails = String(Deno.env.get("MANAGER_EMAIL") ?? "").trim();

    const recipientSet = new Set<string>();
    if (isValidEmail(rawClientEmail)) {
      recipientSet.add(rawClientEmail.toLowerCase());
    }
    for (const part of rawManagerEmails.split(/[;,]/)) {
      const candidate = part.trim().toLowerCase();
      if (isValidEmail(candidate)) {
        recipientSet.add(candidate);
      }
    }

    const recipients = Array.from(recipientSet);
    if (recipients.length === 0) {
      return new Response(
        JSON.stringify({
          error:
            "Nenhum destinatario valido configurado no chamado ou em MANAGER_EMAIL.",
        }),
        {
          status: 422,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    // Trava atomica anti-spam: garante disparo unico antes de chamar o Resend
    const { data: claimedRow, error: claimError } = await adminClient
      .from("chamados")
      .update({ comprovante_enviado_em: new Date().toISOString() })
      .eq("token_url", token)
      .eq("status", "aprovado_pendente")
      .is("comprovante_enviado_em", null)
      .select("id")
      .maybeSingle();

    if (claimError) {
      throw new Error(`Falha ao registrar trava de envio: ${claimError.message}`);
    }

    if (!claimedRow) {
      return new Response(
        JSON.stringify({
          error: "Comprovante de e-mail ja foi enviado para este orcamento.",
        }),
        {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    claimedByThisRequest = true;
    claimedToken = token;

    const numeroAtsSafe = escapeHtml(String(chamado.numero_ats || "S/N"));
    const razaoSocialSafe = escapeHtml(
      String(chamado.razao_social || chamado.cliente_razao_social || "Cliente"),
    );
    const responsavelSafe = escapeHtml(
      String(chamado.responsavel_aceite_nome || "Responsavel"),
    );
    const pdfUrlSafe = escapeHtml(pdfUrl);

    const htmlContent = `
      <div style="font-family: Arial, sans-serif; color: #1a237e; max-width: 600px; margin: 0 auto; border: 1px solid #e0e0e0; border-radius: 8px; overflow: hidden;">
        <div style="background-color: #1A237E; padding: 20px; text-align: center; color: white;">
          <h2 style="margin: 0;">Comprovante de Aprovacao de Orcamento</h2>
          <p style="margin: 5px 0 0 0; opacity: 0.9;">Chamado ATS: <strong>${numeroAtsSafe}</strong></p>
        </div>
        <div style="padding: 25px; color: #333333; line-height: 1.6;">
          <p>Ola,</p>
          <p>Confirmamos que a proposta tecnica de prestacao de servicos referente ao chamado <strong>${numeroAtsSafe}</strong> foi <strong>APROVADA</strong> digitalmente.</p>

          <div style="background-color: #f4f6f9; padding: 15px; border-radius: 6px; margin: 20px 0;">
            <p style="margin: 0 0 8px 0;"><strong>Cliente:</strong> ${razaoSocialSafe}</p>
            <p style="margin: 0 0 8px 0;"><strong>Aprovado por:</strong> ${responsavelSafe}</p>
            <p style="margin: 0;"><strong>Status Atual:</strong> Aprovado / Aguardando Execucao</p>
          </div>

          <p>A via oficial da proposta com os termos aceitos e assinatura digital esta disponivel para download:</p>
          <div style="text-align: center; margin: 25px 0;">
            <a href="${pdfUrlSafe}" style="background-color: #2E7D32; color: white; padding: 12px 24px; text-decoration: none; border-radius: 5px; font-weight: bold; display: inline-block;">
              Baixar Proposta Assinada (PDF)
            </a>
          </div>
          <p style="font-size: 12px; color: #777777; margin-top: 30px; border-top: 1px solid #eeeeee; padding-top: 15px;">
            Este e um e-mail automatico gerado pelo sistema de gestao ATS. Nao responda a esta mensagem.
          </p>
        </div>
      </div>
    `;

    const resendResponse = await fetch("https://api.resend.com/emails", {
      method: "POST",
      signal: AbortSignal.timeout(15000),
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${resendApiKey}`,
      },
      body: JSON.stringify({
        from: resendFrom,
        to: recipients,
        subject: `Proposta Aprovada - Chamado ${String(chamado.numero_ats || "ATS")}`,
        html: htmlContent,
      }),
    });

    const resendData = await resendResponse.json();
    if (!resendResponse.ok) {
      throw new Error(`Resend API error: ${JSON.stringify(resendData)}`);
    }

    return new Response(
      JSON.stringify({ success: true, data: resendData }),
      {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  } catch (error) {
    if (claimedByThisRequest && adminClient && claimedToken) {
      try {
        await adminClient
          .from("chamados")
          .update({ comprovante_enviado_em: null })
          .eq("token_url", claimedToken);
      } catch (_) {}
    }

    console.error("[send-orcamento-email] Erro interno:", error);

    return new Response(
      JSON.stringify({
        error: "Erro interno ao processar o envio do comprovante.",
      }),
      {
        status: 500,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  }
});
