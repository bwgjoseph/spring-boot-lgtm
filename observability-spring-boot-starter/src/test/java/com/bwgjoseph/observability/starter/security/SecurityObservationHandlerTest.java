package com.bwgjoseph.observability.starter.security;

import com.bwgjoseph.observability.starter.LgtmObservabilityProperties;
import io.micrometer.observation.Observation;
import io.micrometer.tracing.Baggage;
import io.micrometer.tracing.BaggageInScope;
import io.micrometer.tracing.Tracer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.security.authentication.AnonymousAuthenticationToken;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.authority.AuthorityUtils;
import org.springframework.security.core.context.SecurityContextHolder;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class SecurityObservationHandlerTest {

    @AfterEach
    void clearSecurityContext() {
        SecurityContextHolder.clearContext();
    }

    @Test
    void closesBaggageScopeOnStop() {
        Tracer tracer = mock(Tracer.class);
        Baggage baggage = mock(Baggage.class);
        BaggageInScope scope = mock(BaggageInScope.class);
        when(tracer.getBaggage("userId")).thenReturn(baggage);
        when(baggage.makeCurrent(anyString())).thenReturn(scope);
        authenticateAs("alice");

        SecurityObservationHandler handler = new SecurityObservationHandler(tracer, new LgtmObservabilityProperties());
        Observation.Context context = new Observation.Context();

        handler.onStart(context);
        verify(scope, never()).close();

        handler.onStop(context);
        verify(scope).close();
    }

    @Test
    void closesBaggageScopeOnError() {
        Tracer tracer = mock(Tracer.class);
        Baggage baggage = mock(Baggage.class);
        BaggageInScope scope = mock(BaggageInScope.class);
        when(tracer.getBaggage("userId")).thenReturn(baggage);
        when(baggage.makeCurrent(anyString())).thenReturn(scope);
        authenticateAs("alice");

        SecurityObservationHandler handler = new SecurityObservationHandler(tracer, new LgtmObservabilityProperties());
        Observation.Context context = new Observation.Context();

        handler.onStart(context);
        handler.onError(context);

        verify(scope).close();
    }

    @Test
    void anonymousObservationNeverTouchesBaggageAndDoesNotReCloseAPriorScope() {
        Tracer tracer = mock(Tracer.class);
        Baggage baggage = mock(Baggage.class);
        BaggageInScope scope = mock(BaggageInScope.class);
        when(tracer.getBaggage("userId")).thenReturn(baggage);
        when(baggage.makeCurrent(anyString())).thenReturn(scope);

        SecurityObservationHandler handler = new SecurityObservationHandler(tracer, new LgtmObservabilityProperties());

        // An authenticated request opens, then correctly closes, its own baggage scope - this is
        // what used to leak before the fix (the scope was opened but never closed, so the
        // ThreadLocal-backed baggage value would still read as "current" for whatever the next
        // request on the same pooled thread happened to be).
        authenticateAs("alice");
        Observation.Context first = new Observation.Context();
        handler.onStart(first);
        handler.onStop(first);
        verify(scope).close();
        verify(baggage, org.mockito.Mockito.times(1)).makeCurrent(anyString());

        // A later, unrelated anonymous observation must not touch baggage at all (it has its own
        // Context, so it cannot re-close alice's scope either way, but it must not call
        // makeCurrent again or otherwise interact with the tracer's baggage).
        authenticateAsAnonymous();
        Observation.Context second = new Observation.Context();
        handler.onStart(second);
        handler.onStop(second);

        verify(scope, org.mockito.Mockito.times(1)).close();
        verify(baggage, org.mockito.Mockito.times(1)).makeCurrent(anyString());
    }

    private void authenticateAs(String username) {
        Authentication authentication = new UsernamePasswordAuthenticationToken(username, "N/A",
                AuthorityUtils.NO_AUTHORITIES);
        SecurityContextHolder.getContext().setAuthentication(authentication);
    }

    private void authenticateAsAnonymous() {
        Authentication authentication = new AnonymousAuthenticationToken("key", "anonymousUser",
                AuthorityUtils.createAuthorityList("ROLE_ANONYMOUS"));
        SecurityContextHolder.getContext().setAuthentication(authentication);
    }
}
