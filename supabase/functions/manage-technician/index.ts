// ==============================================================================
// Supabase Edge Function: manage-technician
// Criação, edição, desativação (offboarding real) e remoção de técnicos
// Runtime: Deno / TypeScript
// ==============================================================================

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
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
}

async function revokeUserSessions(
  supabaseUrl: string,
  adminKey: string,
  userId: string,
): Promise<{ ok: boolean; status: number }> {
  const logoutRes = await fetch(
    `${supabaseUrl}/auth/v1/admin/users/${encodeURIComponent(userId)}/logout`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${adminKey}`,
        apikey: adminKey,
        "Content-Type": "application/json",
      },
      signal: AbortSignal.timeout(10000),
    },
  );
  if (!logoutRes.ok && logoutRes.status !== 404) {
    const errBody = await logoutRes.text().catch(() => "");
    console.error(`[manage-technician] Falha ao revogar sessões (${logoutRes.status}):`, errBody);
    return { ok: false, status: logoutRes.status };
  }
  return { ok: true, status: logoutRes.status };
}

function jsonResponse(body: unknown, status = 200, corsHeaders: Record<string, string>) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

interface ManageTechnicianPayload {
  action?: "create" | "update" | "deactivate" | "delete";
  id?: string;
  nome?: string;
  email?: string;
  password?: string;
  telefone?: string;
  especialidade?: string | null;
}

serve(async (req: Request) => {
  const corsHeaders = getCorsHeaders(req);

  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({ error: "Método não permitido." }, 405, corsHeaders);
  }

  try {
    const authHeader = req.headers.get("Authorization");
    if (!authHeader || !authHeader.startsWith("Bearer ")) {
      return jsonResponse({ error: "Cabeçalho Authorization ausente ou inválido." }, 401, corsHeaders);
    }

    const jwtToken = authHeader.replace("Bearer ", "").trim();
    const supabaseUrl = (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/+$/, "");
    const adminKeyName = ["SUPABASE", "SERVICE", "ROLE", "KEY"].join("_");
    const adminKey = Deno.env.get(adminKeyName) ?? "";

    if (!supabaseUrl || !adminKey) {
      return jsonResponse({ error: "Configuração administrativa do servidor incompleta." }, 500, corsHeaders);
    }

    const supabaseAdmin = createClient(supabaseUrl, adminKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    // 1. Valida JWT do usuário chamador
    const { data: authData, error: authError } = await supabaseAdmin.auth.getUser(jwtToken);
    if (authError || !authData?.user) {
      return jsonResponse({ error: "Sessão inválida ou expirada." }, 401, corsHeaders);
    }

    // 2. Verifica permissão de Gerente ativo na tabela public.usuarios
    const { data: callerRow, error: callerError } = await supabaseAdmin
      .from("usuarios")
      .select("id, role, perfil, ativo")
      .eq("id", authData.user.id)
      .maybeSingle();

    const callerRole = String(callerRow?.role || callerRow?.perfil || "").toLowerCase().trim();
    if (
      callerError ||
      callerRow?.ativo === false ||
      !["gerente", "gerente_tecnico"].includes(callerRole)
    ) {
      return jsonResponse({ error: "Apenas gerentes ativos podem gerenciar contas de técnicos." }, 403, corsHeaders);
    }

    const payload: ManageTechnicianPayload = await req.json();
    const action = payload.action;

    if (action === "create") {
      const nome = String(payload.nome ?? "").trim();
      const email = String(payload.email ?? "").trim().toLowerCase();
      const password = String(payload.password ?? "").trim();
      const telefone = String(payload.telefone ?? "").trim();
      const especialidade = payload.especialidade ? String(payload.especialidade).trim() : null;

      if (!nome) return jsonResponse({ error: "Nome do técnico é obrigatório." }, 400, corsHeaders);
      if (!email || !email.includes("@")) return jsonResponse({ error: "E-mail válido é obrigatório." }, 400, corsHeaders);
      if (password.length < 10) return jsonResponse({ error: "A senha inicial deve ter pelo menos 10 caracteres." }, 400, corsHeaders);
      if (!telefone) return jsonResponse({ error: "Telefone de contato é obrigatório." }, 400, corsHeaders);

      const { data: createdAuth, error: createAuthError } = await supabaseAdmin.auth.admin.createUser({
        email,
        password,
        email_confirm: true,
        user_metadata: {
          nome,
          telefone,
          especialidade: especialidade ?? "",
          role: "tecnico",
        },
        app_metadata: {
          role: "tecnico",
        },
      });

      if (createAuthError || !createdAuth?.user) {
        const msg = createAuthError?.message?.includes("already been registered")
          ? "Já existe uma conta cadastrada com este e-mail."
          : (createAuthError?.message ?? "Falha ao criar conta de acesso no Auth.");
        return jsonResponse({ error: msg }, 400, corsHeaders);
      }

      const newUserId = createdAuth.user.id;
      const { data: insertedRow, error: insertError } = await supabaseAdmin
        .from("usuarios")
        .upsert({
          id: newUserId,
          nome,
          email,
          telefone,
          especialidade: especialidade && especialidade.length > 0 ? especialidade : null,
          role: "tecnico",
          perfil: "tecnico",
          ativo: true,
        })
        .select()
        .single();

      if (insertError) {
        await supabaseAdmin.auth.admin.deleteUser(newUserId);
        return jsonResponse({ error: `Falha ao registrar técnico em public.usuarios: ${insertError.message}` }, 400, corsHeaders);
      }

      return jsonResponse({ ok: true, tecnico: insertedRow }, 200, corsHeaders);
    }

    if (action === "update") {
      const id = String(payload.id ?? "").trim();
      const nome = String(payload.nome ?? "").trim();
      const telefone = String(payload.telefone ?? "").trim();
      const especialidade = payload.especialidade ? String(payload.especialidade).trim() : null;
      const password = payload.password ? String(payload.password).trim() : "";

      if (!id) return jsonResponse({ error: "ID do técnico é obrigatório." }, 400, corsHeaders);
      if (!nome) return jsonResponse({ error: "Nome do técnico é obrigatório." }, 400, corsHeaders);
      if (password && password.length < 10) {
        return jsonResponse({ error: "A nova senha deve ter pelo menos 10 caracteres." }, 400, corsHeaders);
      }

      const { data: targetUser, error: targetErr } = await supabaseAdmin
        .from("usuarios")
        .select("id, role, perfil")
        .eq("id", id)
        .maybeSingle();

      if (targetErr) {
        return jsonResponse({ error: `Erro ao verificar perfil alvo: ${targetErr.message}` }, 400, corsHeaders);
      }
      if (!targetUser) {
        return jsonResponse({ error: "Técnico não encontrado." }, 404, corsHeaders);
      }
      const targetRole = String(targetUser.role || targetUser.perfil || "").trim().toLowerCase();
      if (targetRole !== "tecnico") {
        return jsonResponse({ error: "Apenas contas com perfil de técnico podem ser alteradas por esta função." }, 403, corsHeaders);
      }

      const updateAuthPayload: Record<string, unknown> = {
        user_metadata: {
          nome,
          telefone,
          especialidade: especialidade ?? "",
          role: "tecnico",
        },
      };
      if (password) {
        updateAuthPayload.password = password;
      }

      const { error: authUpdErr } = await supabaseAdmin.auth.admin.updateUserById(id, updateAuthPayload);
      if (authUpdErr) {
        return jsonResponse({ error: `Erro ao atualizar credenciais no Auth: ${authUpdErr.message}` }, 400, corsHeaders);
      }

      if (password) {
        const revokeRes = await revokeUserSessions(supabaseUrl, adminKey, id);
        if (!revokeRes.ok) {
          return jsonResponse(
            { error: "Senha atualizada, mas falha ao revogar sessões ativas." },
            502,
            corsHeaders,
          );
        }
      }

      const { data: updatedRow, error: updErr } = await supabaseAdmin
        .from("usuarios")
        .update({
          nome,
          telefone,
          especialidade: especialidade && especialidade.length > 0 ? especialidade : null,
        })
        .eq("id", id)
        .select()
        .single();

      if (updErr) {
        return jsonResponse({ error: `Erro ao atualizar perfil em public.usuarios: ${updErr.message}` }, 400, corsHeaders);
      }

      return jsonResponse({ ok: true, tecnico: updatedRow }, 200, corsHeaders);
    }

    if (action === "deactivate") {
      const id = String(payload.id ?? "").trim();
      if (!id) return jsonResponse({ error: "ID do técnico é obrigatório." }, 400, corsHeaders);
      if (id === authData.user.id) {
        return jsonResponse({ error: "Você não pode desativar sua própria conta de acesso." }, 400, corsHeaders);
      }

      const { data: targetUser, error: targetErr } = await supabaseAdmin
        .from("usuarios")
        .select("id, role, perfil")
        .eq("id", id)
        .maybeSingle();

      if (targetErr) {
        return jsonResponse({ error: `Erro ao verificar perfil alvo: ${targetErr.message}` }, 400, corsHeaders);
      }
      if (!targetUser) {
        return jsonResponse({ error: "Técnico não encontrado." }, 404, corsHeaders);
      }
      const targetRole = String(targetUser.role || targetUser.perfil || "").trim().toLowerCase();
      if (targetRole !== "tecnico") {
        return jsonResponse({ error: "Apenas contas com perfil de técnico podem ser desativadas por esta função." }, 403, corsHeaders);
      }

      // 1. Marca ativo = false em public.usuarios (bloqueio imediato em RLS via private.is_active_staff)
      const { error: deactRowErr } = await supabaseAdmin
        .from("usuarios")
        .update({ ativo: false })
        .eq("id", id);
      if (deactRowErr) {
        return jsonResponse({ error: `Erro ao inativar técnico em public.usuarios: ${deactRowErr.message}` }, 400, corsHeaders);
      }

      // 2. Bane o usuário no Supabase Auth para impedir novos logins ou renovação de token
      const { error: banErr } = await supabaseAdmin.auth.admin.updateUserById(id, {
        ban_duration: "876000h",
      });
      if (banErr) {
        return jsonResponse({ error: `Erro ao bloquear usuário no Auth: ${banErr.message}` }, 400, corsHeaders);
      }

      // 3. Revoga imediatamente todas as sessões e refresh tokens ativos via Admin Auth API
      const revokeRes = await revokeUserSessions(supabaseUrl, adminKey, id);
      if (!revokeRes.ok) {
        return jsonResponse(
          { error: "Conta inativada, mas falha ao revogar sessões ativas." },
          502,
          corsHeaders,
        );
      }

      return jsonResponse({ ok: true, deactivated: true }, 200, corsHeaders);
    }

    if (action === "delete") {
      const id = String(payload.id ?? "").trim();
      if (!id) return jsonResponse({ error: "ID do técnico é obrigatório." }, 400, corsHeaders);
      if (id === authData.user.id) {
        return jsonResponse({ error: "Você não pode excluir sua própria conta de acesso." }, 400, corsHeaders);
      }

      const { data: targetUser, error: targetErr } = await supabaseAdmin
        .from("usuarios")
        .select("id, role, perfil")
        .eq("id", id)
        .maybeSingle();

      if (targetErr) {
        return jsonResponse({ error: `Erro ao verificar perfil alvo: ${targetErr.message}` }, 400, corsHeaders);
      }
      if (!targetUser) {
        return jsonResponse({ error: "Técnico não encontrado." }, 404, corsHeaders);
      }
      const targetRole = String(targetUser.role || targetUser.perfil || "").trim().toLowerCase();
      if (targetRole !== "tecnico") {
        return jsonResponse({ error: "Apenas contas com perfil de técnico podem ser excluídas por esta função." }, 403, corsHeaders);
      }

      // Revoga sessões ativas antes de excluir a conta
      await revokeUserSessions(supabaseUrl, adminKey, id);

      const { error: delRowErr } = await supabaseAdmin.from("usuarios").delete().eq("id", id);
      if (delRowErr) {
        return jsonResponse({ error: `Erro ao excluir registro em public.usuarios: ${delRowErr.message}` }, 400, corsHeaders);
      }

      const { error: delAuthErr } = await supabaseAdmin.auth.admin.deleteUser(id);
      if (delAuthErr && !delAuthErr.message.toLowerCase().includes("not found")) {
        return jsonResponse({ error: `Erro ao remover usuário do Auth: ${delAuthErr.message}` }, 400, corsHeaders);
      }

      return jsonResponse({ ok: true }, 200, corsHeaders);
    }

    return jsonResponse({ error: "Ação inválida. Use create, update, deactivate ou delete." }, 400, corsHeaders);
  } catch (err) {
    console.error("[manage-technician] Erro interno:", err);
    return jsonResponse({ error: "Erro interno no servidor." }, 500, corsHeaders);
  }
});
