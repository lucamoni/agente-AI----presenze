import jax
import jax.numpy as jnp
import optax
import numpy as np
from typing import Any

# Pure JAX MLP
class PreferenceModel:
    def __init__(self, key_seed=42):
        self.key = jax.random.PRNGKey(key_seed)
        self.params = None
        self.learning_rate = 0.01
        self.optimizer = optax.adam(self.learning_rate)
        self.opt_state = None

    def _init_layer(self, rng, in_dim, out_dim):
        k1, k2 = jax.random.split(rng)
        w = jax.random.normal(k1, (in_dim, out_dim)) * jnp.sqrt(2.0/in_dim)
        b = jnp.zeros(out_dim)
        return {'w': w, 'b': b}

    def init_params(self, input_dim=5):
        k1, k2, k3, k4 = jax.random.split(self.key, 4)
        # Layer 1: input -> 256 (Deep)
        l1 = self._init_layer(k1, input_dim, 256)
        # Layer 2: 256 -> 128
        l2 = self._init_layer(k2, 256, 128)
        # Layer 3: 128 -> 64
        l3 = self._init_layer(k3, 128, 64)
        # Layer 4: 64 -> 1 (Output)
        l4 = self._init_layer(k4, 64, 1)
        
        self.params = {'l1': l1, 'l2': l2, 'l3': l3, 'l4': l4}
        self.opt_state = self.optimizer.init(self.params)

    @staticmethod
    def forward(params, x):
        # x shape: (batch, input_dim)
        
        # Layer 1
        x = jnp.dot(x, params['l1']['w']) + params['l1']['b']
        x = jax.nn.relu(x)
        
        # Layer 2
        x = jnp.dot(x, params['l2']['w']) + params['l2']['b']
        x = jax.nn.relu(x)
        
        # Layer 3
        x = jnp.dot(x, params['l3']['w']) + params['l3']['b']
        x = jax.nn.relu(x)

        # Output Layer
        x = jnp.dot(x, params['l4']['w']) + params['l4']['b']
        x = jax.nn.sigmoid(x)
        return x

    def loss_fn(self, params, x, y):
        preds = self.forward(params, x)
        return jnp.mean((preds - y) ** 2)

    @staticmethod
    def _train_step_jit(params, opt_state, x, y, optimizer):
        # Needs to be static or passed in a way that respects JIT
        # We'll define the loss closure inside
        def loss(p):
            preds = PreferenceModel.forward(p, x)
            return jnp.mean((preds - y) ** 2)
            
        loss_val, grads = jax.value_and_grad(loss)(params)
        updates, new_opt_state = optimizer.update(grads, opt_state)
        new_params = optax.apply_updates(params, updates)
        return new_params, new_opt_state, loss_val

    def train_step(self, x, y):
        if self.params is None:
            self.init_params(x.shape[1])
            
        # JIT compile the step for performance (optional but good for "JAXness")
        step_fn = jax.jit(self._train_step_jit, static_argnums=(4,))
        
        self.params, self.opt_state, loss_val = step_fn(
            self.params, self.opt_state, x, y, self.optimizer
        )
        return float(loss_val)

    def predict(self, features):
        if self.params is None:
            self.init_params(features.shape[1])
        # Use JIT for inference too
        return jax.jit(self.forward)(self.params, features)
